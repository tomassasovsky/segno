/*
 * engine_private.h — cross-TU engine internals shared by the portable core
 * (engine.c) and the per-OS translation units (engine_linux.c / engine_apple.c /
 * engine_windows.c).
 *
 * This is the full `struct le_engine` definition plus the handful of helpers a
 * per-OS seam body needs to reach into engine state (the JACK pin hook touches
 * engine->context.backend, engine->device.jack.*, engine->in/out_channels, and
 * publishes engine->a_in/out_channels). It is NOT the FFI surface
 * (segno_engine_api.h) and NOT the test surface (engine_internal.h) — it is the
 * private contract between the engine's own translation units.
 *
 * Must be self-contained and idempotent: other TUs include it, so it cannot rely
 * on any .c's include order.
 */
#ifndef SEGNO_ENGINE_PRIVATE_H
#define SEGNO_ENGINE_PRIVATE_H

/* The struct holds atomic_* fields; pull in <stdatomic.h> explicitly rather than
 * relying on it arriving transitively via lockfree_ring.h. <string.h> backs the
 * memcpy-based float<->bits helpers below. */
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

#include "audio_ring.h"        /* le_audio_ring (performance-recording taps) */
#include "engine_fx_lx_pumper.h" /* le_lx_pumper (the Looper X's Pumper) */
#include "engine_fx_lx_slicer.h" /* le_lx_slicer (the Looper X's Slicer) */
#include "layer_staging_ring.h" /* le_layer_staging_ring (retired-layer persistence) */
#include "le_device_backend.h" /* le_device_backend (the device-backend seam) */
#include "le_clock_send.h"     /* le_clock_anchor, le_clock_out (#1228 Part 6) */
#include "le_midi_out_port.h"  /* le_midi_out_port */
#include "le_midi_port.h"      /* le_midi_port (the native MIDI input sink, #1228) */

/* What le_midi_ports_drain hands its consumers, in ring order (#1228). */
typedef enum le_midi_dispatch_kind {
  LE_MIDI_DISPATCH_EVENT = 0,   /* one message of the current binding */
  LE_MIDI_DISPATCH_GAP = 1,     /* messages were lost here (a full ring) */
  LE_MIDI_DISPATCH_LOST = 2,    /* the bound device went away */
  LE_MIDI_DISPATCH_REBOUND = 3, /* the binding ended or changed: everything
                                 * earlier from this port is over */
} le_midi_dispatch_kind;
#include "le_clock_follow.h"   /* le_clock_follow (the MIDI clock follower, #1228) */
#include "engine_telemetry.h"  /* le_cb_timing (audio-callback telemetry, #722) */
#include "engine_read_head.h"
#include "engine_bridge.h"     /* le_bridge (the pitch bridge, #1675) */
#include "engine_fade.h"
#include "lockfree_ring.h"     /* le_command, le_ring */
#include "loop_clock.h"        /* le_loop_clock */
#include "segno_engine_api.h"  /* le_engine typedef, le_config, le_device_info,
                                * LE_MAX_CHANNELS / LE_MAX_TRACKS / LE_MAX_LANES
                                * / LE_MAX_MONITORED_INPUTS / LE_FX_MAX /
                                * LE_FX_PARAMS / LE_VIZ_POINTS */
#include "instrument_devices.h" /* LE_INST_DEVICE_COUNT */
#include "instrument_fx.h"      /* le_fx_slot */
#include "miniaudio.h"         /* ma_device, ma_context, ma_device_id */
#include "perf_log_ring.h"     /* le_perf_log_ring (performance event log) */
#include "tempo_grid.h"        /* le_grid_frames_per_bar (le_retime_length) */

#ifdef __cplusplus
extern "C" {
#endif

#define LE_RING_CAPACITY 256u

/* Performance event log (part 3): the largest burst one callback logs is a
 * take start or a Bounce that publishes every lane's chain (SEG-199): each
 * lane's switch and length, then every slot and every setting of it. The
 * rest (half the ring) takes a command storm in the same drain interval. The
 * control-side ring is far smaller since it only ever sees human-paced UI
 * edits. Both power of two, matching every other ring in this engine. */
#define LE_PERF_LOG_RING_CAPACITY 32768u
_Static_assert(LE_PERF_LOG_RING_CAPACITY >
                   LE_MAX_LANES * (2 + LE_FX_MAX * (1 + LE_FX_PARAMS)),
               "the log ring holds a recipe for every lane at once");
#define LE_PERF_LOG_CTRL_RING_CAPACITY 512u

/* How close to the recorded tempo a tempo change returns the song to it
 * exactly (#1179 Part 4a M1): the MIDI clock plan's real-change threshold. */
#define LE_TEMPO_SNAP_BPM 0.05f

/* How far past the longest loop a retime may come out and still stop there: a
 * frame of the slowest device rate is a little over two of the fastest, or over
 * four at 192 kHz. */
#define LE_RETIME_SLACK_FRAMES 5

/* Per-track buffer pool size: one live buffer plus up to LE_POOL_SLOTS-1 undo/
 * redo layers (one per overdub pass). Buffers are allocated lazily, so memory
 * grows only as deep as the user actually overdubs; past the cap the oldest
 * undo layer is evicted and its slot recycled. Only the slot POINTER tables are
 * sized by this (2 KB per lane), not audio. */
#define LE_POOL_SLOTS 256

/* One slot of le_track.a_dub_idle: 0 to LE_POOL_SLOTS. */
#define LE_DUB_IDLE_BITS 10

/* grid_prev_beat: sound the beat under way at the next frame (an external
 * Start whose downbeat is less than a beat old). */
#define LE_GRID_BEAT_NOW (-2)

/* Retired-layer staging (part 5, D-LAYER): this ring is engine-wide, shared
 * by every track, so it must cover the worst case across ALL of them, not
 * just one — LE_MAX_TRACKS * LE_POOL_SLOTS, i.e. every slot on every track
 * retiring before the drain thread's next ~250ms cycle, still fits without
 * dropping a layer. (One usable slot is reserved to distinguish full from
 * empty, per the ring's own invariant.) Already a power of two, as the ring
 * requires. It holds pointers. */
#define LE_LAYER_STAGING_RING_CAPACITY (LE_MAX_TRACKS * (unsigned)LE_POOL_SLOTS)

/* Undo-layer buffers are sized to the track's ACTUAL loop length rounded up to
 * this quantum (frames), not to max_loop_frames — a 2 s loop's undo layer
 * costs ~2 s of floats, not the 30 s (or 8 min) cap. The quantum keeps slot
 * reuse across small length changes allocation-free. The LIVE buffer of a
 * recording track is the exception: a fresh capture can grow to the cap, so
 * every path that starts a recording first regrows the live slot to
 * max_loop_frames (see le_lane_ensure_slot). */
#define LE_LAYER_QUANTUM 48000

/* The longest recording cap the engine accepts, in seconds at the device rate
 * (the app offers up to 10 minutes). It bounds what a take can lock (#900). */
#define LE_MAX_LOOP_SECONDS 600

/* From this many retired pool buffers on, each one that comes looks for some that
 * can go. */
#define LE_RETIRED_MANY 512

/* Locked memory the standby shadows may hold across all tracks (#900): a
 * standby is kept for the most recently captured tracks while their sum fits,
 * and a punch-in elsewhere takes the fresh-buffer path. */
#define LE_STANDBY_BUDGET_BYTES ((size_t)64 << 20)

/* SAMPLES of live->shadow copy per track per BLOCK FRAME while the undo layer
 * of an overdub that ended gets the part the overdub did not reach
 * (le_dub_fill, #906).
 *
 * Per frame, not per callback: a fixed per-callback chunk costs the same
 * memcpy at every period, so it takes a growing share of a shrinking
 * deadline. The old fixed 32768 samples was ~0.1-0.5 ms for 8 draining tracks,
 * against 667 us at 64 frames / 96 kHz and 333 us at 32 frames. 512 per frame
 * is exactly 32768 at 64 frames, and it keeps the drain RATE (512 x sample
 * rate samples/s) the same at every period, so a drain takes the wall-clock
 * time it always did (a 30 s mono loop in ~0.5 s) while its cost per callback
 * scales with the deadline. The per-track budget is divided by the track's
 * active lane count (the copy runs per lane), and is a whole chunk
 * (LE_DUB_CHUNK) at least. */
#define LE_DRAIN_SAMPLES_PER_FRAME 512

/* ...and never more per callback than the fixed chunk it replaced, so a
 * desktop host's 512- or 1024-frame period cannot turn one callback into
 * megabytes of memcpy. Identical to the old budget at 64 frames and longer;
 * smaller below. */
#define LE_DRAIN_CHUNK_MAX 32768

/* A frames == 0 call (the host tests' drain pump) has no deadline; it drains
 * what one 64-frame callback would. */
#define LE_DRAIN_PUMP_FRAMES 64


/* One looper track.
 *
 * The audio thread only reads pool[a_live] (and writes into it while recording/
 * overdubbing). All undo/redo bookkeeping — the pool, the stacks, and a_live
 * (whose sole writer is the control thread, except LE_CMD_SET_LENGTH's store,
 * fenced by le_track.length_pending) — lives on the control thread, so
 * undo/redo never races the audio callback. */
/* How one chain entry takes the pair it is handed (slice 3e). The accepted
 * design's rack input choice, and a single effect's "Effect input". */
typedef enum {
  LE_FX_CHAN_IN_STEREO = 0, /* the default: left and right as they arrive */
  LE_FX_CHAN_IN_LEFT = 1,   /* the incoming left on both sides */
  LE_FX_CHAN_IN_RIGHT = 2,  /* the incoming right on both sides */
  LE_FX_CHAN_IN_MONO = 3,   /* their average on both sides */
} le_fx_chan_in;

/* How one chain entry hands its result on. Stereo keeps what the effects made
 * and Balance changes the relative level of the two sides; Mono averages them
 * and Pan places the result. Both use the engine's one unity-centre pan law,
 * so centre is bit-identical to no placement at all. */
typedef enum {
  LE_FX_CHAN_OUT_STEREO = 0, /* the default */
  LE_FX_CHAN_OUT_MONO = 1,
} le_fx_chan_out;

/* One entry's channel handling and level, as the audio thread reads it. The
 * gains are precomputed by the setter (le_pan_gains), exactly as a lane's pan
 * gains are, so the per-sample path is two multiplies. */
typedef struct le_fx_chan {
  int32_t in_mode;  /* le_fx_chan_in */
  int32_t out_mode; /* le_fx_chan_out */
  float gl;         /* the balance's (or pan's) gains */
  float gr;
  float level; /* applied after the effects and after the output choice */
  /* LE_FX_RACK_* bits: where the entry sits in a rack. An entry with
   * LE_FX_RACK_FIRST carries its RACK's input choice and one with
   * LE_FX_RACK_LAST its output side (output choice, gains and level), which
   * fx_apply_chain applies around the rack whatever those entries are, while
   * any entry of the rack is on (fx_rack_head, fx_rack_output). */
  int32_t rack;
} le_fx_chan;

/* One output bus's per-block snapshot (slice 3b): its chain and facts, read
 * once per buffer by snapshot_output_bus. */
typedef struct le_obus_snap {
  int32_t fx_count;
  int32_t fx_type[LE_FX_MAX];
  float fx_params[LE_FX_MAX][LE_FX_PARAMS];
  int32_t fx_enabled[LE_FX_MAX];
  int has_fx;
  float level;
  float gl;
  float gr;
  int muted;
  int mono;
  /* Enabled channels of the pair (out_enabled bits). Every source already
   * masks by out_enabled before summing and the frame starts zeroed, so a
   * disabled channel reads 0 either way; these gate what is WRITTEN, and
   * which channels Mono averages. */
  int en_l;
  int en_r;
  /* False for a bus at its defaults with no chain: nothing to do per frame. */
  int active;
} le_obus_snap;

/* One buffer's worth of every chain's published configuration, read once at
 * the top of the audio callback and used by every stage below it.
 *
 * Per-buffer scratch, not state: nothing here survives the callback that
 * wrote it. It is a named struct only so it can live in [le_engine] instead
 * of on the audio thread's stack — see the `fx_snap` field for why.
 *
 * `count` is the active chain length, `pre_count` where its Pre run ends,
 * `type` / `params` / `enabled` the per-slot configuration (the enable bits
 * already folded against the chain's own flag, D-EFFBITS), and `has` whether
 * the chain is worth running at all. */
typedef struct le_fx_snapshot {
  /* The Loop stage: one chain per lane of every track. */
  int32_t lane_count[LE_MAX_TRACKS][LE_MAX_LANES];
  int32_t lane_pre_count[LE_MAX_TRACKS][LE_MAX_LANES];
  int32_t lane_type[LE_MAX_TRACKS][LE_MAX_LANES][LE_FX_MAX];
  float lane_params[LE_MAX_TRACKS][LE_MAX_LANES][LE_FX_MAX][LE_FX_PARAMS];
  int32_t lane_enabled[LE_MAX_TRACKS][LE_MAX_LANES][LE_FX_MAX];
  int lane_has[LE_MAX_TRACKS][LE_MAX_LANES];

  /* The Track stage: one chain per track's stereo bus. */
  int32_t trk_count[LE_MAX_TRACKS];
  int32_t trk_pre_count[LE_MAX_TRACKS];
  int32_t trk_type[LE_MAX_TRACKS][LE_FX_MAX];
  float trk_params[LE_MAX_TRACKS][LE_FX_MAX][LE_FX_PARAMS];
  int32_t trk_enabled[LE_MAX_TRACKS][LE_FX_MAX];
  int trk_has[LE_MAX_TRACKS];

  /* The All tracks recorded-mix chain: one config for every destination. */
  int32_t at_count;
  int32_t at_pre_count;
  int32_t at_type[LE_FX_MAX];
  float at_params[LE_FX_MAX][LE_FX_PARAMS];
  int32_t at_enabled[LE_FX_MAX];
  int at_has;

  /* The Input stage: one live-monitor chain per hardware input. */
  int32_t mon_count[LE_MAX_MONITORED_INPUTS];
  int32_t mon_type[LE_MAX_MONITORED_INPUTS][LE_FX_MAX];
  float mon_params[LE_MAX_MONITORED_INPUTS][LE_FX_MAX][LE_FX_PARAMS];
  int32_t mon_enabled[LE_MAX_MONITORED_INPUTS][LE_FX_MAX];
  int mon_has[LE_MAX_MONITORED_INPUTS];

  /* The output stage: one destination's chain and facts each. */
  le_obus_snap obus[LE_MAX_OUTPUT_BUSES];
} le_fx_snapshot;

/* Audio-thread-owned DSP state for one effects chain (LE_FX_MAX entries), reset
 * per entry when its type changes. svf_* are the state-variable filter
 * integrators; lfo is an LFO phase (0..1, TREMOLO depth); delay is a
 * lazily allocated ring
 * (the control thread allocates before posting the command) of fx_delay_frames
 * samples (DELAY's, the OCTAVER's input FIFO, and the lines of the kinds
 * that keep the rest of their state in a kind block: ECHO and the reverbs);
 * fx_lp is a generic one-pole low-pass memory (OCTAVER tone). The
 * OCTAVER's phase-vocoder working set lives in the `oct` sub-state (its heap
 * buffers are control-thread allocated alongside the delay ring). A slot is only
 * ever one type at a time, so these reuse freely. Each lane and each live
 * monitor lane owns one of these, running its own non-destructive chain. */

/* ---- Resumable YIN difference-function pass -------------------------------
 *
 * The cumulative-mean-normalized difference function is (lags x integration)
 * serial double accumulates: at 96 kHz the tuner's is 384 x 384 = 147k, which
 * on one callback is the entire 333 us budget of a 32-frame period on the
 * appliance's A76. The pass is therefore resumable — the tuner advances it a
 * slice at a time across callbacks, and its result is consumed at a ~43 ms
 * cadence, so spreading it over a few dozen blocks changes nothing observable.
 * The PSOLA octaver slices its own pass the same way, across each hop (#913).
 *
 * le_psola_detect_band is le_yin_begin + one unbounded le_yin_step_lanes +
 * le_yin_finish, so the sliced and the one-shot paths run the same arithmetic
 * in the same order and cannot drift apart. `x` and `dp` are borrowed, not
 * owned: the caller keeps both alive and unchanged for the life of the pass
 * (the one-shot form uses stack buffers; the tuner uses a frozen snapshot in
 * le_tuner_pass, the PSOLA octaver one in its scratch). No array member,
 * so this type carries none of the octaver's tuning constants and can live
 * beside the rest of the DSP state here. The engine embeds it in le_engine
 * (the tuner): a field added here moves every field the mixer reads after
 * it (#1755's follow-up), so state for one caller goes in that caller. */
/* The lags the difference function works out together (le_lag_sums and
 * le_yin_step_lanes, engine_fx.c, #1755): the caller holds their sums in
 * its own LE_YIN_GROUP doubles, outside this type, so the pass stays the
 * size the engine's tuner has always embedded. */
#define LE_YIN_GROUP 8
typedef struct le_yin_pass {
  const float* x; /* analysis window; maxlag + integ contiguous samples */
  float* dp;      /* d'(tau) output, at least maxlag + 1 floats */
  int32_t minlag;
  int32_t maxlag;
  int32_t integ; /* difference-function integration length (n - maxlag) */
  int32_t tau;   /* next lag to accumulate; > maxlag once the pass is done */
  double cum;    /* running sum of d(1..tau-1) — YIN's normalizer */
} le_yin_pass;

/* A coarse period refined at the device rate (le_refine_*, engine_fx.c): the
 * plain difference function over lags [lo, hi] around it, `integ` samples
 * long, resumable a lag at a time. Shared by the tuner and the PSOLA octaver,
 * whose coarse passes run decimated by up to LE_REFINE_SPAN_MAX. */
#define LE_REFINE_SPAN_MAX 8
typedef struct le_lag_refine {
  int32_t lo;
  int32_t hi;
  int32_t integ;
  int32_t tau;  /* next lag to accumulate */
  int32_t best; /* index into d[] of the smallest lag seen so far */
  float d[2 * LE_REFINE_SPAN_MAX + 2];
} le_lag_refine;

/* The PSOLA octaver's pitch detection in flight (#913), sliced across its
 * hops: a coarse YIN pass over a decimated window, then a narrow kernel-rate
 * refinement (le_psola_pass_*, engine_fx.c). It lives at the end of the
 * octaver's heap scratch (le_ps, engine_fx.h), with the windows it reads, so
 * only octaver slots carry it. */
typedef struct le_psola_pass {
  int32_t phase;  /* 0 idle, 1 coarse, 2 refinement */
  int32_t end;    /* the ring index the pass's input ends at */
  int32_t credit; /* iterations the pass may spend, carried tick to tick */
  float conf;     /* the coarse pass's voicing confidence */
  float coarse;   /* the coarse period, in kernel samples */
  le_yin_pass yin;
  le_lag_refine ref;
  double yin_sums[LE_YIN_GROUP]; /* the pass's lags worked out ahead */
} le_psola_pass;

/* The OCTAVER's phase-vocoder (and, in part 4, PSOLA) working set for one chain
 * slot on one channel. The three pointers are heap buffers the control thread
 * allocates when the slot becomes OCTAVER (sized by the LE_PV_* constants in
 * engine.c) and frees on retype/reset/destroy; everything else is plain scalar
 * state the audio thread owns. The PSOLA fields are defined now but unused until
 * part 4, so that PR needs no struct/ABI change. le_fx_state holds 128 of
 * these and every lane, track and monitor a le_fx_state, so a field added
 * here moves what the mixer reads and slows it (#1755's follow-up): new
 * per-channel state goes in the scratch (le_oct_aux, engine_fx.h). */
typedef struct le_octaver_state {
  float* out;        /* synthesis overlap-add accumulator, LE_PV_OUT long */
  /* Each bin's phase at the latest analysis, length LE_PV_BINS: the next
   * analysis reads it as the previous frame's, the shift stage as this
   * frame's. */
  float* last_phase;
  float* sum_phase;  /* accumulated synthesis phase per bin, length LE_PV_BINS */
  /* Samples into the current hop: PV counts up to LE_PV_HOP and runs one
   * stage of a frame at each quarter; PSOLA counts down to its next YIN pass. Seeded so the heavy
   * ticks land on this instance's frames of the engine clock, not at 0
   * (le_oct_seeded_ticks, engine_fx.c). */
  int32_t hop_count;
  int32_t out_pos;   /* PSOLA's read/write phase in the OLA accumulator */
  /* PSOLA: the smoothed period (kernel samples) and voicing, and the grain
   * marks: the analysis mark's distance behind the head, and the samples
   * until the next synthesis mark, each to a fraction of a sample. */
  float period;
  float voiced;
  /* PSOLA's grain/dry crossfade, following the voicing's soft gate in
   * 10 ms a sample (SEG-98): the voicing moves once a detection, and a
   * crossfade that stepped with it clicked at a note's start. */
  float gate;
  float in_epoch;
  float out_epoch;
  /* Shared: per-sample param smoothing + mode-switch gain-dip (D1/D2/H3). */
  float sm_shift;
  float sm_tone;
  float sm_mix;
  int32_t cur_mode; /* 0 = phase vocoder, 1 = PSOLA */
  /* Ticks left in the window after le_fx_entry_reset (LE_PV_LATENCY long)
   * in which the wet voice has played nothing yet, so the mode
   * follows the settings at once, with no gain dip (#1482). */
  int32_t fresh;
  float xfade;      /* equal-power gain-dip envelope during a mode switch (1 = steady) */
  /* The hop split's frame state (LE_PV_SCRATCH floats, engine_fx.h; PSOLA's
   * detection windows and its le_psola_pass instead in PSOLA mode, since the
   * two modes never run together), the
   * shift ratio and formant setting read when the frame was analysed, and
   * whether a frame has been analysed since the last reset (the later stages
   * wait for one, so a reset never synthesises a stale scratch). */
  float* scratch;
  float frame_ratio;
  int32_t frame_formants_move;
  int32_t analysed;
  /* At rates other than 48 kHz the kernel runs at 48 kHz (#1547): the
   * input at the rate and the kernel's output at 48 kHz, each
   * LE_OCT_RS_RING samples, indexed by their absolute frame (fx_octaver_process;
   * heap, made in fx_octaver_prepare). */
  float* rs_in;
  float* rs_out;
} le_octaver_state;

/* Per-kind DSP state for the kinds that keep it on the heap (#887 part 4).
 *
 * Each slot owns a list of blocks, one per kind the slot has held, each its
 * own fork-shielded, prefaulted allocation (le_rt_alloc_prefaulted,
 * rt_alloc.h) sized for that kind and made on the control thread the first
 * time the slot is prepared for it. A block is never freed while the owner
 * lives, so a retype never frees memory the audio thread may still read;
 * the blocks go at owner reset or destroy, with the delay rings.
 *
 * `head` is the control thread's list (pushed with release); `cur` is the
 * audio thread's: the block of the type it last ran. When the type it runs
 * differs from cur's, or le_fx_entry_reset cleared cur, it walks the list,
 * clears the block and runs the kind's update with settle set, so no kind
 * ever reads another's state or a stale one of its own. */
struct le_fx_kind_block;
typedef struct le_fx_kind_slot {
  struct le_fx_kind_block *_Atomic head;    /* control pushes, audio walks */
  struct le_fx_kind_block* cur;             /* audio thread */
} le_fx_kind_slot;
typedef struct le_fx_kinds {
  le_fx_kind_slot slot[LE_FX_MAX];
} le_fx_kinds;

/* Per-slot DSP state is carried per channel ([slot][chan], chan 0 = left,
 * 1 = right) so the whole chain runs in full stereo: a slot colours its left and
 * right independently. A mono source seeds l == r, so a symmetric chain produces
 * l == r and is audibly unchanged. The delay-ringed effects (DELAY / ECHO /
 * OCTAVER) own a ring per channel (delay[slot][0] and [1]); the REVERB packs its
 * two stereo banks into the single ring delay[slot][0] (delay[slot][1] stays
 * NULL) — see fx_reverb_rkprocess. */
/* The musical time an effect chain runs at (#887 part 10, Architecture 7):
 * the beat, in quarter notes, of FX clock frame [anchor_clock], and the
 * quarter notes each frame advances, so the beat at clock c is
 * anchor_beat + (c - anchor_clock) * qpf. The live engine re-anchors it
 * whenever the beat leaves that line (a loop top, a tempo change) and logs
 * each anchor (LE_PLOG_FX_TEMPO), so a render sees the same beat at the
 * same frame. [num]/[den] are the time signature (a bar is num * 4 / den
 * quarters). With no tempo set the engine runs at 120 BPM. */
typedef struct le_fx_tempo {
  uint32_t anchor_clock;
  double anchor_beat;
  float qpf;
  int32_t num, den;
  /* The chords the Harmonizer's Auto mode sings on from this frame, one of
   * each source (engine_chords.h), and where a chain asks for one: NULL in a
   * render, which sings on the chords it is given. */
  uint32_t chords;
  _Atomic uint32_t* chords_asked;
} le_fx_tempo;

/* The FX clock and musical time of a chain that does not run inside the
 * callback's first frame loop (#1515): a monitor chain, run as a job on a
 * worker or inline, and the output buses, run in the second loop. Its
 * le_fx_state reads [a_frame] through clock_src and [tempo] through tempo,
 * as a lane reads le_engine::a_fx_frame and fx_tempo. Whoever runs the chain
 * sets both to the frame it processes, from the block's tempo events
 * (le_fx_par), so the chain sees exactly the clock and beat a lane sees at
 * that frame. The callback sets [a_frame] to the block's first frame before
 * its command drain, as it sets a_fx_frame, so a reset there seeds against
 * the same frame. The control thread only ever reads [a_frame]. */
typedef struct le_fx_time {
  _Atomic uint32_t a_frame;
  le_fx_tempo tempo;
} le_fx_time;

/* ---- Effects on more than one core (#1515) ----
 *
 * The callback's frame loop runs in blocks of up to LE_FX_BLOCK frames, each
 * in three steps: the first loop (the tempo, the input, the tracks, the
 * click's schedule, the transport), then the block's jobs, then the second
 * loop (the monitors, the click, the backing, the output buses, the
 * audition, the master bus). A job is one monitor input's whole chain over
 * the block. With no workers the callback runs the jobs itself, in job
 * order; with workers it releases them and claims them alongside the
 * workers, then waits until every one is done (docs/plan/
 * 2026-10-29-feat-multicore-effects-plan.md, section 5). The device's
 * period on the console (64 frames) is one block. */
#define LE_FX_BLOCK 256

/* le_fx_par.viz: the loop viz tap's decision at a frame, made in the first
 * loop (where the loop length and the cursor's resets live) and carried out
 * in the second (where the frame's output peak is known). Otherwise the
 * bucket the cursor left, whose peak is stored (or nothing, when it is out of
 * range). */
#define LE_FX_VIZ_NONE INT32_MIN         /* no loop: no tap */
#define LE_FX_VIZ_SAME (INT32_MIN + 1)   /* the same bucket: accumulate */

/* What one block's jobs read and write. The callback writes everything
 * above [mon_l] before it releases the jobs; the jobs write [mon_l] and
 * [mon_r] (each its own rows) and their monitors' chain states; the callback
 * reads them after the join. Track jobs (#1729) read the same block facts,
 * le_engine.trk_job_mon_n and trk_job_t, and their le_trk_job records, and
 * write those records and their tracks' lane and bus chain states, under the
 * same ordering. The release store of [a_claim] and each job's
 * release increment of [a_done], paired with acquire loads, order all of it.
 * Everything from [click_l] on is the callback's own record of the first
 * loop for the second. Lives in the engine (locked and fork-shielded,
 * rt_alloc.h), never on a stack. */
typedef struct le_fx_par {
  /* (epoch << 32) | the next job to claim. The epoch is the [a_gen] value
   * the round was released under, so a thread can never claim a job of
   * another round. */
  _Atomic uint64_t a_claim;
  unsigned char pad_claim[56];
  _Atomic uint32_t a_done; /* jobs of the current round finished */
  unsigned char pad_done[60];
  /* The futex word the workers sleep on: bumped once per released round. */
  _Atomic uint32_t a_gen;
  unsigned char pad_gen[60];
  /* When the callback last woke the workers (le_now_ns), for their wake
   * latency (telemetry). */
  _Atomic uint64_t a_wake_ns;
  _Atomic int32_t a_quit;
  /* The workers running. Written by the control thread while no callback
   * can run (the pool's start and stop); read by the callback. */
  _Atomic int32_t a_workers;

  uint32_t f0;    /* the block's first frame in the callback's buffer */
  uint32_t n;     /* its frames */
  uint32_t clock; /* the FX clock of frame f0 */
  const float* in; /* the device input */
  int32_t ch_in, sr, fx_cap;
  int32_t jobs;
  /* The monitor each job runs; a job from le_engine.trk_job_mon_n on runs a
   * track's chains instead (#1729). */
  int32_t job_mon[LE_MAX_MONITORED_INPUTS];
  /* The chains' tempo before the block's first frame, and every anchor the
   * first loop set: tev[k] from frame tev_at[k] of the block on. */
  le_fx_tempo tempo0;
  int32_t tev_n;
  int32_t tev_at[LE_FX_BLOCK];
  le_fx_tempo tev[LE_FX_BLOCK];
  uint8_t owned[LE_FX_BLOCK]; /* 1: the latency harness owned the frame */
  /* Each job's output, by monitor: its chain's output before the monitor's
   * volume and pan. */
  float mon_l[LE_MAX_MONITORED_INPUTS][LE_FX_BLOCK];
  float mon_r[LE_MAX_MONITORED_INPUTS][LE_FX_BLOCK];
  /* The click's sample at each frame, when it sounds there (click_frame). */
  float click_l[LE_FX_BLOCK];
  float click_r[LE_FX_BLOCK];
  uint8_t click_sounds[LE_FX_BLOCK];
  int32_t viz[LE_FX_BLOCK]; /* LE_FX_VIZ_* or the bucket to store */
} le_fx_par;

/* ---- A track's chains as a job (#1729) ----
 *
 * In a block whose track chains run as jobs, the mixer (mix_tracks_frame_jobs,
 * engine_mix_jobs.c) runs everything a frame needs up to each lane's chain and
 * records, per frame, what the rest of the track's frame needs: each lane's
 * pair before its chain, its pan, gain and gates, and the track's own facts.
 * A job then runs the track's lane chains, pans, gains and its track chain
 * over the block, frame by frame (le_trk_job_run), and the callback sums
 * every track onto the outputs after the join, in the order the mixer did
 * (le_trk_jobs_end), so the output is the same sample for sample. The
 * callback runs a track's job itself, up to the frame it is at, before it
 * changes anything the job reads (le_trk_jobs_flush): a print engaging, a
 * Stop's tail clear, a capture image's recipes, a heard lane's own chain. */
#define LE_TJ_PRESENT 1u /* the lane was mixed at this frame */
#define LE_TJ_CHAIN 2u   /* its chain runs (has_fx and no print covers it) */
#define LE_TJ_ROUTES 4u  /* its pair reaches its route */
#define LE_TJ_GATE_OK 8u /* its gate is open */
#define LE_TJ_TRK_FX 1u      /* the track's own chain is non-empty */
#define LE_TJ_TRK_PRINTED 2u /* the whole-track print plays */
#define LE_TJ_TRK_CLEAR 4u   /* the chain's Pre run loses its tails here */

typedef struct le_trk_job_lane {
  /* In: the lane's pair before its chain (the mixer's wl, wr), or its heard
   * pair, which runs no chain. The job overwrites them with the pair after
   * its chain, pan and (with no track chain) gain. */
  float l[LE_FX_BLOCK];
  float r[LE_FX_BLOCK];
  float pan_l[LE_FX_BLOCK];
  float pan_r[LE_FX_BLOCK];
  float gain[LE_FX_BLOCK]; /* the track's gain x fade x the lane's gate */
  float mg[LE_FX_BLOCK];   /* the lane's mute gain */
  uint32_t mask[LE_FX_BLOCK]; /* its outputs (out_mask & out_enabled) */
  uint8_t flags[LE_FX_BLOCK]; /* LE_TJ_* */
  /* The block's frames whose chain the callback has run ahead of the job
   * (le_trk_lane_flush), which then clears their LE_TJ_CHAIN. */
  uint32_t chain_done;
  /* In, at the frames whose live_on has the lane: the live input joining the
   * track's pair with it (SEG-125), which input, and its gain on each side
   * (fade, gate, trim, level and pan). */
  float live_l[LE_FX_BLOCK];
  float live_r[LE_FX_BLOCK];
  uint8_t live_src[LE_FX_BLOCK];
} le_trk_job_lane;

typedef struct le_trk_job {
  le_trk_job_lane lane[LE_MAX_LANES];
  /* In: the track's facts at each frame. */
  uint8_t flags[LE_FX_BLOCK]; /* LE_TJ_TRK_* */
  float print_l[LE_FX_BLOCK]; /* the whole-track print's pair, when printed */
  float print_r[LE_FX_BLOCK];
  float bus_gain[LE_FX_BLOCK]; /* the track's gain x fade, for its chain */
  float sg[LE_FX_BLOCK];       /* the track's solo gain */
  /* Out: the track chain's pair after its gates, and its outputs. */
  float bus_l[LE_FX_BLOCK];
  float bus_r[LE_FX_BLOCK];
  uint32_t bus_mask[LE_FX_BLOCK];
  int32_t lane_n;  /* the block's active lanes */
  uint32_t done;   /* the block's frames the job has run */
  int32_t tev;     /* the next of the block's tempo anchors to replay */
  le_fx_tempo tempo; /* the tempo at the job's frame (tev's) */
  /* The clock and tempo the track's chains read while the block runs as
   * jobs (le_fx_time): set per frame by the job. */
  le_fx_time time;
  /* The live input through the track's chain (SEG-125), written by
   * le_live_frame while live_in is not 0 or may turn so: the lanes it joins
   * at each frame, the loudest of their fades, which holds the track's output
   * open, and the outputs of those lanes. live_in: every input the block's
   * frames so far took, whose chains the job waits for. */
  uint8_t live_on[LE_FX_BLOCK];
  float live_mg[LE_FX_BLOCK];
  uint32_t live_mask[LE_FX_BLOCK];
  uint64_t live_in;
} le_trk_job;

/* ---- The live input through a track's chain (SEG-125, engine_live.h) ----
 *
 * The a_ fields are the control thread's (direct stores, read once per
 * callback); the rest is the callback's, and the frame arrays are what its
 * first loop leaves for the second. */
typedef struct le_live {
  _Atomic int32_t a_mode[LE_MAX_TRACKS]; /* LE_MONITOR_THROUGH_* */
  _Atomic int32_t a_armed;               /* the armed track + 1, 0 for none */
  _Atomic int32_t a_auto[LE_MAX_MONITORED_INPUTS]; /* on While recording */
  int32_t mode[LE_MAX_TRACKS]; /* the callback's copies */
  int32_t armed;               /* -1 for none */
  int on; /* some track may be live, or some gate is the engine's */
  int chain_on[LE_MAX_TRACKS]; /* the track chain has an effect running */
  /* Tracks: tracks may carry a live signal this callback; want does at this
   * frame; sounding still fades one or holds it; clear waits for it to leave
   * before its Pre run loses its tails (a Stop); hold keeps off its print
   * until that run holds nothing the live signal left. */
  uint32_t tracks, want, sounding, clear, hold;
  /* Inputs: inputs has its gate and ordinary gain below; governed is opened
   * and closed here; may_open may open this callback; open can sound. */
  uint64_t inputs, governed, may_open, open;
  /* Governed until its gate is where the player's own setting has it: no
   * longer on While recording for any track. let_open: that setting is on. */
  uint64_t letting_go, let_open;
  int32_t src[LE_MAX_TRACKS][LE_MAX_LANES]; /* the input a lane's gain is of */
  float gain[LE_MAX_TRACKS][LE_MAX_LANES];
  /* The lane's level on each side, moved over the same ~10 ms: a take's start
   * sets the source image's balance and pan in one frame. */
  float side_l[LE_MAX_TRACKS][LE_MAX_LANES];
  float side_r[LE_MAX_TRACKS][LE_MAX_LANES];
  float gate_now[LE_MAX_MONITORED_INPUTS];
  float trim[LE_MAX_MONITORED_INPUTS];
  float gate[LE_MAX_MONITORED_INPUTS][LE_FX_BLOCK];
  float ord[LE_MAX_MONITORED_INPUTS][LE_FX_BLOCK]; /* left on the input's
                                                    * ordinary path */
  /* What the capture's log last said (LE_PLOG_LIVE_TRACK): -1 for none. */
  int32_t logged_track;
  uint64_t logged_inputs;
} le_live;

/* One worker's telemetry, written by that worker only (le_fx_workers_
 * telemetry has the meaning), plus the test hook that holds it. */
typedef struct le_fx_worker_tm {
  _Atomic uint64_t a_wakes;
  _Atomic uint64_t a_wake_ns_total;
  _Atomic uint32_t a_wake_ns_max;
  _Atomic uint64_t a_wake_hist[LE_FX_WAKE_BUCKETS];
  _Atomic uint64_t a_jobs;
  _Atomic uint64_t a_job_ns_total;
  _Atomic uint32_t a_job_ns_max;
  /* le_engine_hold_fx_worker_for_test: 1 keeps the worker from claiming. */
  _Atomic int32_t a_hold;
  unsigned char pad[64];
} le_fx_worker_tm;

/* The callback's side of the same telemetry, written by the callback only. */
typedef struct le_fx_round_tm {
  _Atomic uint64_t a_rounds;
  _Atomic uint64_t a_callback_jobs;
  _Atomic uint64_t a_join_waits;
  _Atomic uint64_t a_join_ns_total;
  _Atomic uint32_t a_join_ns_max;
} le_fx_round_tm;

/* Where one of the Looper X's beat-locked kinds is (engine_fx.c, the
 * block): whether it is set up, the rate and tempo it was set up at, the
 * block it is in with the beat at that block's first frame, the beat the
 * next block starts on if the beat keeps its line, and how far it left it
 * entering this one. */
typedef struct le_fx_lx_beat {
  int32_t primed;
  int32_t sr;
  float qpf;
  int32_t started;
  uint32_t block;
  uint32_t clock; /* the last frame it ran */
  double beat;
  double next;
  double jump;    /* how far the beat left its line at the last frame */
  float line_qpf; /* the tempo the block's line is drawn at */
  int32_t source; /* LE_LX_SONG or LE_LX_OWN, 0 for none yet */
  double cycles;  /* LE_LX_OWN: the cycles it was at, */
  double speed;   /* and those it moved a frame */
} le_fx_lx_beat;

/* A slot's Pumper or Slicer runtime (fx_pumper_process, fx_slicer_process):
 * the kind's state, where it is, the settings it last saw (the Pumper's
 * rate, depth and its ducks a second by time, 0 by note) and (the Pumper)
 * the time signature its Bar is for. Zeroed when a kind lands on the slot,
 * so the kind sets itself up on its first frame. */
typedef struct le_fx_rhythm {
  le_fx_lx_beat at;
  float knob[3];
  int32_t sig;
  union {
    le_lx_pumper pump;
    le_lx_slicer slice;
  } kind;
} le_fx_rhythm;

typedef struct le_fx_state {
  /* Octaver hop-stagger seed (#915): this CHAIN's quarter of the octaver
   * hop, in samples (0, 64, 128 or 192). le_engine_create gives each chain
   * owner one (le_fx_*_hop_seed, engine_fx.h) and the octaver adds its slot
   * (le_pv_hop_phase, engine_fx.c). 0, the calloc'd default, suits a
   * standalone state that is not a copy of a live owner (a test harness).
   * The offline renderers stand in for a live owner and copy its seed. Written once by
   * the control thread before any audio runs; read-only afterwards. */
  int32_t hop_seed;
  /* This chain owner's own number (le_fx_*_owner_id, engine_fx.h), which
   * seeds its effects' random draws (le_fx_kind_seed). 0, the calloc'd
   * default, is also track 0's lane 0. Set and copied as [hop_seed] is. */
  int32_t owner_id;
  /* The clock an octaver's hop is anchored to (#941): the engine frame
   * (mod 2^32) of the sample being processed, so its heavy ticks fall on
   * absolute frames whatever instant it was reset at. A live owner reads the
   * engine's own frame through [clock_src] (le_engine::a_fx_frame, set by
   * le_engine_create), which the audio thread advances once per frame, so
   * every reset site sees the right frame without setting anything. An
   * offline render leaves [clock_src] NULL and sets [clock] to the live frame
   * it stands for before each sample. A state nobody clocks (a test
   * harness) stays at 0, and its phase then counts from its reset. */
  const _Atomic uint32_t* clock_src;
  uint32_t clock;
  /* The musical time the chain runs at (le_fx_tempo): the engine's for a
   * live owner, a render's own for an offline one, NULL for a state nobody
   * clocks (120 BPM from its clock 0). */
  const le_fx_tempo* tempo;
  /* 1 when [clock] is set every frame (the offline renders), so the octaver
   * checks its counter against it as a live chain does; 0 for a state
   * nobody clocks. */
  int32_t clocked;
  /* The slots that stand for an effect that has been running: a frozen
   * render's every slot (a print, Bounce, a heard tail:
   * le_fx_frozen_state_init), a performance render's slots engaged at arm.
   * A kind whose state takes longer than a lap to settle lands in its
   * steady state when the slot's block is first made (LE_FX_DYN_STEADY),
   * which uses the slot's bit up: a later reset (an enable, a retype) starts
   * from power-on, as live. 0 on a live chain. */
  uint64_t steady;
  _Static_assert(LE_FX_MAX <= 64, "le_fx_state::steady holds a bit a slot");
  /* Per slot, a steady start worked out ahead on a control thread
   * (le_fx_steady_prepare): what it is for (the Amp's bias target; 0 for
   * none) and the value (its bias where the glide from power-on stalls). */
  float steady_hint[LE_FX_MAX][2];
  /* 1 for a state that runs on an audio thread (a plugin's): a steady start
   * only copies a prepared value and never works one out; without one that
   * fits, the kind starts from power-on. */
  int32_t steady_rt;
  float svf_ic1[LE_FX_MAX][2];
  float svf_ic2[LE_FX_MAX][2];
  float lfo[LE_FX_MAX][2];
  /* A clock LFO's last frame, or its own frame count for a state nobody
   * clocks (its phase then counts from its reset, as it always did), and the
   * rate it last ran at (le_clock_cycles, #1620). */
  uint32_t lfo_frame[LE_FX_MAX];
  double lfo_rate[LE_FX_MAX];
  float* delay[LE_FX_MAX][2];
  /* The delay rings of each slot (bit c for delay[slot][c]) the thread that
   * runs the chain knows to be allocated: marked when a kind that runs on the
   * ring lands on the slot (le_fx_entry_reset), cleared when the ring is
   * freed. A ring the control thread is still allocating for a coming retype
   * is not among them, so a slot running another kind reads only these
   * (#1522), and a ring an earlier kind left keeps being cleared with the
   * slot. Written by that thread, and by the control thread only while no
   * thread runs the chain (le_fx_free_delay). */
  uint8_t ring_known[LE_FX_MAX];
  int32_t delay_pos[LE_FX_MAX][2];
  float fx_lp[LE_FX_MAX][2];
  le_octaver_state oct[LE_FX_MAX][2];
  /* The octaver at rates other than 48 kHz (fx_octaver_process, #1547):
   * whether the slot's kernel is resampled; the kernel tick it is on (its
   * hop keeps to these, as it keeps to the clock at 48 kHz); the last frame
   * it ran (the clock's, or its own count in a state nobody clocks); the
   * kernel tick it starts on; and where it is: 0 to start on the next
   * frame (after a reset, or a frame that does not follow the last), 1
   * waiting for that tick, 2 running. */
  int32_t oct_rs[LE_FX_MAX];
  /* The resampler tables the slot was prepared with (fx_octaver_prepare;
   * NULL at 48 kHz): engine_fx.c's le_oct_rs, made once per rate and never
   * freed. */
  const struct le_oct_rs* oct_tab[LE_FX_MAX];
  uint32_t oct_tick[LE_FX_MAX];
  uint32_t oct_frame[LE_FX_MAX];
  uint32_t oct_n0[LE_FX_MAX];
  int32_t oct_run[LE_FX_MAX];
  /* The Pumper's and the Slicer's runtime. */
  le_fx_rhythm rhythm[LE_FX_MAX];
  /* The Mode delay's line (fx_mode_delay_process): its own seconds-long
   * ring and runtime, allocated by its prepare for the slots that hold
   * one; NULL elsewhere. */
  struct le_fx_line *_Atomic line[LE_FX_MAX];
  /* Per-slot enable-crossfade runtime (fx_apply_chain). DSP state — owned by
   * whichever thread runs the chain (the audio thread live; the render thread
   * offline), NOT published config: the published flags live on the chain
   * owner (le_lane / le_monitor_input a_fx_enabled / a_fx_chain_enabled).
   * enable_mix is the dry/wet crossfade position (1.0 = fully wet, 0.0 =
   * fully bypassed); enable_target is the last-observed effective enabled bit
   * for edge detection; enable_warmup counts the samples a just-re-enabled
   * latency-bearing slot (the octaver) is fed input while its output is
   * still discarded, so its delay-matched dry tap is warm before the ramp-in
   * (no silence hole); enable_clear_cooldown spaces the re-enable ring
   * clears so a whole-chain stomp never memsets every ring in one callback.
   * Seeded SETTLED at the current target by le_lane_reset /
   * le_monitor_input_reset so fresh chains do not fade in; a slot the chain
   * is not processing is settled to bypass by the per-buffer snapshot when
   * its effective bit is 0 (see snapshot_lane_fx), so a processing gap can
   * never strand a ramp mid-fade. */
  float enable_mix[LE_FX_MAX];
  int32_t enable_target[LE_FX_MAX];
  int32_t enable_warmup[LE_FX_MAX];
  int32_t enable_clear_cooldown;
  /* Bit s: built-in slot s put out a NaN or an infinity (SEG-73), played as
   * silence. Callback-owned; the output buses reset those slots. */
  uint64_t broken;
  /* Bypass tail drain (slice 3b; accepted: "bypass sends new audio dry and
   * drains old wet tails"). enable_drain marks a bypassed slot that still
   * runs on a silent feed (0 = settled, skipped); enable_quiet counts
   * consecutive samples below the floor. A complete delay-memory horizon
   * of quiet settles the drain. These fields are callback-owned, but
   * le_engine_get_snapshot reads enable_drain on the control thread
   * (#1733): it is only ever 0 or 1, stored whole (LE_FX_DRAIN_STORE) and
   * read with a relaxed load. */
  int32_t enable_drain[LE_FX_MAX];
  int32_t enable_quiet[LE_FX_MAX];
  /* 1 once a lane chain's output has reached LE_FX_DRAIN_FLOOR since the
   * lane's snapshot last cleared it (#1870): le_fx_note_output sets it
   * wherever the lane's chain runs, whichever thread runs it, and the
   * snapshot reads it after the block's jobs have joined
   * (le_lane_chain_sleeps). Unused on other chains. */
  int32_t out_loud;
  /* A rack's crossfade, kept on its LAST entry and advanced at its head
   * (fx_rack_head): rack_mix is how much of the rack's input and output
   * sides apply (1 while any of its entries is on, 0 with all of them off),
   * ramped at the enable rate.
   * rack_primed 0 means the next use settles it at its target without a
   * ramp: a zeroed state, a fresh structure (le_fx_rack_reset) and a print
   * engaging all start there, so none of them fades. Callback-owned. */
  float rack_mix[LE_FX_MAX];
  int32_t rack_primed[LE_FX_MAX];
  /* A parallel section's path gains (LE_FX_RACK_DUB_PATH and
   * LE_FX_RACK_AMB_PATH), kept on its
   * first entry: [0] the Amb path's A(m), [1] the Dub path's D(m), each
   * slewed toward its target at the enable rate so a moving Amb-Dub Mix
   * never steps. path_primed 0 settles them at their targets on the next
   * use, as rack_primed does. Callback-owned. */
  float path_gain[LE_FX_MAX][2];
  int32_t path_primed[LE_FX_MAX];
  /* For an LE_FX_PLUGIN slot: the hosted-plugin slot handle the audio thread
   * forwards to, or NULL. The control thread publishes/retracts it
   * (engine_plugin.c); the audio thread only loads it (fx_plugin_process). A
   * NULL or not-ready slot renders dry passthrough — no plugin is ever created
   * or freed on the audio thread (D-LIFE). An atomic array of pointers to
   * le_plugin_slot. */
  le_plugin_slot *_Atomic plugin[LE_FX_MAX];

  /* Per-entry channel handling and level (slice 3e), cached from the owner's
   * published atomics ONCE PER BUFFER by le_fx_chan_snapshot and read per
   * sample from here — the same two-tier arrangement the enable bits use, and
   * the reason fx_apply_chain needs no extra parameter and no per-lane stack
   * array for it.
   *
   * The accepted design puts these around each instance: the input choice
   * before its effects, the output choice and then the level after them.
   *
   * chan_any is the topology gate: 0 (a zeroed state, and every chain at its
   * defaults) means fx_apply_chain does not look at `chan` at all, so an
   * untouched chain is bit-identical to the pre-slice-3e engine. A fresh
   * le_fx_state is therefore SAFE zeroed — nothing has to remember to seed a
   * unity level — and any renderer that wants the channel handling seeds
   * `chan` and sets the flag explicitly. */
  int32_t chan_any;
  le_fx_chan chan[LE_FX_MAX];
  /* Per-kind state (#887 part 4): NULL until the control thread prepares
   * the first slot of a kind that keeps state on the heap (le_fx_prepare),
   * then that table for good. Published with release; see le_fx_kinds.
   * Last in the struct so nothing before it moves. */
  struct le_fx_kinds *_Atomic kinds;
  /* The octaver on a mono pair (#1914): LE_OCT_STEREO runs both
   * channels; LE_OCT_MONO runs the left alone and copies it to the right,
   * whose state (but for its input ring, kept written) then stands for the
   * left's and is brought up to it (le_oct_leave_mono) before anything else
   * reads it; LE_OCT_TRY checks, at the next sample whose channels are equal,
   * whether the two states are, and goes mono if they are. Audio thread only.
   * After kinds, so nothing the mixer reads moves. */
  uint8_t oct_mono[LE_FX_MAX];
} le_fx_state;

/* le_fx_state.oct_mono's values. A zeroed state is LE_OCT_STEREO: only a
 * type's landing (le_fx_entry_reset) lets a slot try. */
#define LE_OCT_STEREO 0
#define LE_OCT_MONO 1
#define LE_OCT_TRY 2

/* [x] through the sound trigger's detector high-pass (#1623): the two
 * sections [c] (le_engine.trig_hp_c) with their states [z], transposed
 * direct form II. A non-finite result (a driver glitch) would stay in the
 * states for good: they start clean and the sample reads 0. The drain's
 * idle detector (#1767) runs it off the audio thread; the callback keeps its
 * own copy (le_trigger_hp, engine_process.c), the same arithmetic, so the
 * pinned hot path (#1719) is untouched. A change to one is a change to
 * both. */
static inline float le_trigger_hp_step(float c[2][5], float z[2][2],
                                       float x) {
  for (int k = 0; k < 2; ++k) {
    const float* b = c[k];
    const float y = b[0] * x + z[k][0];
    z[k][0] = b[1] * x - b[3] * y + z[k][1];
    z[k][1] = b[2] * x - b[4] * y;
    x = y;
  }
  if (!isfinite(x)) {
    memset(z, 0, sizeof(float) * 4);
    return 0.0f;
  }
  return x;
}

/* The unity-centre pan/balance law (accepted design, slice 3; documented on
 * le_engine_set_lane_pan): the near side stays at unity and the far side falls
 * on a quarter-sine. Centre is bit-identical to no pan.
 *
 * In the header because both threads need it: the audio thread's ring handlers
 * store a lane's pan gains with it, and the control thread precomputes an FX
 * entry's channel gains with it (slice 3e). */
static inline void le_pan_gains(float pan, float* gl, float* gr) {
  if (pan > 1.0f) pan = 1.0f;
  if (pan < -1.0f) pan = -1.0f;
  if (pan == 0.0f) {
    *gl = 1.0f;
    *gr = 1.0f;
    return;
  }
  /* Exactly silent at the hard side (cosf(pi/2) is not quite 0). */
  const float far = fabsf(pan) >= 1.0f ? 0.0f : cosf(fabsf(pan) * 1.57079632679f);
  *gl = pan > 0.0f ? far : 1.0f;
  *gr = pan < 0.0f ? far : 1.0f;
}

/* The Quantize correction a source render carries (SEG-306): the setting, and
 * the grid whose lines the notes move to. All zero is as played. */
typedef struct le_loop_quant {
  int32_t set;   /* le_loop_quant_pack: the note value and the amount */
  int32_t beats; /* denominator notes in `span` frames */
  int32_t span;
  int32_t ts_num, ts_den;
  int32_t once; /* played once: its end does not run into its start */
} le_loop_quant;

/* A Quantize setting in one word, so both halves are always one setting's. */
static inline int32_t le_loop_quant_pack(int32_t note, int32_t percent) {
  return note | percent << 8;
}
static inline int32_t le_loop_quant_note(int32_t set) { return set & 0xff; }
static inline int32_t le_loop_quant_percent(int32_t set) { return set >> 8; }

static inline int le_loop_quant_same(const le_loop_quant* a,
                                     const le_loop_quant* b) {
  return a->set == b->set && a->beats == b->beats && a->span == b->span &&
         a->ts_num == b->ts_num && a->ts_den == b->ts_den &&
         a->once == b->once;
}

/* One rendered Loop-stage wet-cache entry (FX v3 part 2): a lane's full loop,
 * pre-rendered through its record-route chain at the volume baked into the key,
 * as INTERLEAVED STEREO floats (chains decorrelate a mono source, so entries
 * are stereo by design [R5] — memory accounting is 2x frames). Immutable once
 * published: the control thread allocates and fully writes it, publishes it
 * via le_lane.a_wet (release), and the audio thread only ever loads + reads it
 * within one buffer. Reclamation is control-thread-only and NON-BLOCKING:
 * retract, then free only after two processed-buffer boundaries (a_frames)
 * have been observed to pass — the engine_plugin.c clear-slot safety rule,
 * observed passively via engine_cache.c's graveyard list rather than a
 * control-thread sleep — so no free can race a load. The key is the full
 * {audio_rev, chain_fp, vol_bits, len} tuple [R1]: the audio thread re-derives
 * the lane's current key every buffer and plays the entry only while every
 * field matches — any mismatch is the same-buffer live fallback. */
typedef struct le_wet_entry {
  uint32_t audio_rev; /* le_track.a_audio_rev at render */
  uint64_t chain_fp;  /* le_lane_pre_fx_fingerprint at render */
  uint32_t vol_bits;  /* le_lane.a_vol_bits at render (D-VOL: pre-chain) */
  int32_t len;        /* frames; == the lane's a_len at render */
  /* Transpose (#1179 Part 3a): kind 0 is a Pre print (above); kind 1 a
   * SOURCE render, the lane's dry take pitch-shifted by `semitones` into
   * out_len MONO frames, pre-chain and pre-volume, so its key fixes
   * chain_fp and vol_bits at 0 (E8: a volume move or a chain edit never
   * re-renders it). A print's semitones is 0 and its out_len its len. */
  int32_t kind;
  int32_t semitones;
  int32_t out_len;
  le_loop_quant quant; /* the notes a source render moved (SEG-306) */
  /* A source render of a lane whose slot holds a heard image (#1713): 3,
   * its pcm the clean take's render then the image's two planes', each
   * out_len frames; otherwise 0 (the clean take's alone). */
  int32_t planes;
  float* pcm;         /* print: interleaved stereo, 2*len; source: mono, out_len
                       * (times `planes` when set) */
  uint64_t last_used; /* control-side LRU stamp (tick counter) */
  int in_use; /* control-side: a print of the current key (SEG-313) */
  /* 0 for a print whose key does not hold the top's place on the lap grid;
   * else 1 + that place (le_fx_lap_position) for the top it was rendered
   * from: a clock LFO in the printed chain (#1620). */
  uint32_t lap_tag;
} le_wet_entry;

/* THE wet-cache key predicate: whether [ent] was rendered for exactly the
 * key {audio_rev, chain_fp, vol_bits, len}. The single definition every
 * comparison site uses — the audio thread's per-buffer verdict
 * (snapshot_lane_cache) and the control side's install/collect/schedule
 * checks (engine_cache.c). When the key grows a dimension, it grows HERE and
 * every site moves together; a hand-expanded comparison that missed a field
 * would be the stale-audio bug class this key exists to preclude. */
static inline int le_wet_entry_key_matches_kind(
    const le_wet_entry* ent, uint32_t audio_rev, uint64_t chain_fp,
    uint32_t vol_bits, int32_t len, int32_t kind, int32_t semitones,
    int32_t out_len, const le_loop_quant* quant) {
  return le_loop_quant_same(&ent->quant, quant) &&
         ent->audio_rev == audio_rev && ent->chain_fp == chain_fp &&
         ent->vol_bits == vol_bits && ent->len == len && ent->kind == kind &&
         ent->semitones == semitones && ent->out_len == out_len;
}
/* A Pre print's key: kind 0, no shift, its own length, as played. */
static inline int le_wet_entry_key_matches(const le_wet_entry* ent,
                                           uint32_t audio_rev,
                                           uint64_t chain_fp,
                                           uint32_t vol_bits, int32_t len) {
  const le_loop_quant none = {0};
  return le_wet_entry_key_matches_kind(ent, audio_rev, chain_fp, vol_bits, len,
                                       0, 0, len, &none);
}

/* How far a stretch render's length may sit from the span it plays over and
 * still serve it (#1179 Part 4a-ii, plan 4.3): 0.5 %, about 9 cents; the
 * head absorbs the residual (it reads the render at speed * out_len /
 * play_len), so a tempo that moves a little does not re-render. */
#define LE_SRC_STRETCH_TOLERANCE_PER_MILLE 5

/* Whether a render `have` frames long may serve a span of `want` frames:
 * within LE_SRC_STRETCH_TOLERANCE_PER_MILLE of it. */
static inline int le_src_len_within(int32_t have, int32_t want) {
  const int64_t d = (int64_t)have - (int64_t)want;
  return (d < 0 ? -d : d) * 1000 <=
         (int64_t)want * LE_SRC_STRETCH_TOLERANCE_PER_MILLE;
}

/* A source render's key (kind 1, E8): chain and volume fixed at 0, keyed on
 * the track's content key (le_track.a_src_key).
 * Whether source render `ent` serves a track whose content key, take length
 * and pitch are key / len / semitones, whose notes Quantize moves as `quant`
 * says, and whose wanted render length is `want_out` (len: no stretch; the
 * span: pitch kept across a retime). The one key predicate, with a stretch
 * within the tolerance. A span within the tolerance of the take already wants
 * the take's own length (le_track_want_out), which the plain render matches
 * exactly. */
static inline int le_src_entry_fits(const le_wet_entry* ent, uint32_t key,
                                    int32_t len, int32_t semitones,
                                    const le_loop_quant* quant,
                                    int32_t want_out, int need_planes) {
  if (!le_wet_entry_key_matches_kind(ent, key, 0, 0, len, 1, semitones,
                                     ent->out_len, quant)) {
    return 0;
  }
  /* [need_planes]: only a render that carries the lane's heard image too
   * (#1713). Any render serves the clean take. */
  if (need_planes && ent->planes <= 1) return 0;
  if (want_out == len || ent->out_len == len) return ent->out_len == want_out;
  return le_src_len_within(ent->out_len, want_out);
}

/* What a chain slot holds beside its published row (le_engine.fx_slot_meta):
 * the identity of the entry whose DSP state it holds (le_fx_recipe.instance),
 * written by the callback when a recipe lands and cleared when a granular
 * type command lands. */
typedef struct le_fx_slot_meta {
  _Atomic uint64_t instance;
} le_fx_slot_meta;

/* Slot [index] no longer holds the entry a recipe put there (a granular type
 * command landed, or its owner was reset), so the next recipe renews it. */
static inline void le_fx_slot_forget(le_fx_slot_meta* meta, int32_t index) {
  atomic_store_explicit(&meta[index].instance, 0u, memory_order_relaxed);
}


/* One recordable input lane — the fundamental unit of captured audio.
 *
 * A lane records exactly one hardware input (a_input_channel, -1 = none) into
 * its own clean mono buffer (pool[a_live]); sibling lanes are NEVER merged.
 * Lanes own only their audio content + per-lane routing/volume/mute + their
 * effects DSP state. The owning track (le_track) drives the shared write head,
 * the one undo span (lanes use the same slot indices in lockstep), and a_live
 * (whose sole writer is the control thread), so undo/redo never races the audio
 * callback.
 *
 * The effects fields are the per-lane record-route chain: a single
 * non-destructive chain run on playback. The recording stays dry. */
/* The source renders a lane keeps published at once (Transpose, #1179): the
 * cache's retained pair, so the callback finds the render for the content a
 * swap brings back (Undo, Redo, Peel) in the same block (review M1). */
#define LE_SRC_CANDIDATES 2

/* A live chain's RUN (#939): the stretch it has played one unchanged key
 * over, counted in its track's laps (le_track::laps). Audio-thread-local.
 * The block-start key check sets [restart]; the mix step then begins the run
 * (le_chain_run_begin), as it does when the chain returns to live play from
 * a print ([live] going 1). [lap0] is the lap count it began at and [at_top]
 * whether it began on a loop top, which is what le_run_matches_print weighs
 * a print against. */
typedef struct le_chain_run {
  uint32_t lap0;
  int32_t at_top;
  int32_t restart;
  int32_t live;
} le_chain_run;

typedef struct le_lane {
  _Atomic int32_t a_input_channel; /* hardware input recorded (-1 = none) */
  _Atomic uint32_t a_output_mask;  /* bitmask of output channels to play to */
  _Atomic uint32_t a_vol_bits;     /* per-lane volume (float bits, 0..1) */
  _Atomic uint32_t a_pan_bits;     /* effective per-lane pan (-1..1) */
  /* Callback-owned source image and independent live mix intent. Atomics above
   * expose their effective composition to render/cache/snapshot readers. */
  float live_level, live_pan, image_gain, image_pan;
  /* The pan's gains (le_pan_gains), written beside a_pan_bits by the ring
   * handler so the audio thread loads two floats per lane per frame instead
   * of computing a cosine. Unity at centre. */
  _Atomic uint32_t a_pan_gl_bits;
  _Atomic uint32_t a_pan_gr_bits;
  _Atomic int32_t a_muted;         /* per-lane mute */
  /* The mute the mixer gates by: a_muted, except while a mute the Rec-mode
   * Stop sent spares the Post tail of the track it stopped, until the track
   * runs again (#1773; le_track::tail_spare_next, le_track_gate_mutes).
   * Written beside a_muted on the audio thread. */
  _Atomic int32_t a_gate_muted;
  int32_t pending_mute; /* audio-thread-local: a mute (1, or
                         * LE_LANE_MUTE_STOP) that arrived while the
                         * track was capturing. Applied (into a_muted) when the
                         * capture ends — a capturing track is never muted, so
                         * the mute punches the capture out and lands with the
                         * finalize (see LE_CMD_SET_LANE_MUTE / the finalize
                         * helpers in engine_process.c). */

  float* pool[LE_POOL_SLOTS]; /* lazily allocated loop buffers */
  int32_t pool_cap[LE_POOL_SLOTS]; /* allocated frames per slot (0 = none).
                                    * Undo layers are quantized to the track's
                                    * length; only a recording live slot needs
                                    * the full max_loop_frames. */
  _Atomic int32_t a_live;     /* pool index the audio thread plays/records */
  _Atomic int32_t a_len;      /* recorded length (== the track's length) */
  /* #595: 1 once THIS lane captured real audio that could still come back —
   * latched by the audio thread when a capture writes the lane (RECORDING /
   * OVERDUBBING with an in-range input), re-latched by session import, and
   * cleared only when nothing on the lane is reachable any more: control-side
   * when the track's whole history dies (le_track_drop_recoverable_if_dead —
   * no live take, no undo/restore shadow, no redo), or by le_lane_reset.
   * The trailing-lane trim's gate. a_len can NOT stand in for this: the
   * shared write head publishes the same growing length onto every active
   * lane (hazard 1 of #594), and a cleared-with-restore take reads len 0
   * while its audio is still one undo away. Safety direction: a stale 1 only
   * declines a trim; a wrong 0 lets the trim eat a restorable take. */
  _Atomic int32_t a_recoverable;
  _Atomic uint32_t a_rms_bits;
  _Atomic uint32_t a_peak_bits;

  /* Per-lane effects chain. Published config (control writes, audio reads once
   * per buffer): an ordered array of LE_FX_MAX entries, of which a_fx_count are
   * active, each with a type and up to LE_FX_PARAMS normalized parameters (a
   * type reads its first le_fx_param_width). Every active entry colors
   * playback in order, on the lane's own `fx` DSP state.
   *
   * a_fx_pre_count splits that order in two (slice 3e). Entries [0,
   * a_fx_pre_count) are Pre: they belong to what the take plays back, so the
   * wet cache renders exactly them from the dry pool and a track Stop takes
   * their tails with the recording. Entries [a_fx_pre_count, a_fx_count) are
   * Post: they run downstream of the player and their tails drain past a
   * Stop. The control thread stores the chain Pre-first, so one boundary
   * index is the whole split; 0 (the default) is an all-Post chain, which is
   * every chain the engine had before this field existed.
   *
   * Enable flags (two levels, both default 1): a_fx_enabled[s] bypasses one
   * slot, a_fx_chain_enabled bypasses the whole chain. The audio thread
   * consumes one EFFECTIVE bit per slot (chain && slot, snapshot_lane_fx) and
   * crossfades each transition over ~LE_FX_ENABLE_RAMP_MS inside
   * fx_apply_chain — no clicks, and NO tail spill on bypass [B7]: a disabled
   * slot's wet output (tail included) fades out over the ramp, then the slot
   * is skipped entirely (bit-exact passthrough). Re-enable resets a built-in
   * slot's DSP state so stale tails never sound (a hosted plugin keeps its
   * own state — no flush seam yet). */
  _Atomic uint32_t a_fx_recipe_revision; /* callback-applied structural recipe */
  _Atomic int32_t a_fx_count;
  _Atomic int32_t a_fx_pre_count; /* leading Pre entries (default 0) */
  _Atomic int32_t a_fx_type[LE_FX_MAX];
  /* float bits, 0..1: this owner's row of le_engine.fx_param_store, set once
   * by le_engine_create. Out of line so the parameter width (32 since #887
   * part 4) does not move the fields after it. */
  _Atomic uint32_t (*a_fx_param)[LE_FX_PARAMS];
  le_fx_slot_meta* fx_meta; /* its row of le_engine.fx_slot_meta */
  _Atomic int32_t a_fx_enabled[LE_FX_MAX]; /* per-slot enable (default 1) */
  _Atomic int32_t a_fx_chain_enabled;      /* whole-chain enable (default 1) */
  /* Per-entry channel handling and level (slice 3e), published like the
   * params: plain atomics the audio thread caches once per buffer. Defaults
   * are stereo in, stereo out, unity gains and unity level, which the audio
   * thread reads as "nothing to do" (le_fx_state.chan_any). */
  _Atomic int32_t a_fx_chan_in[LE_FX_MAX];
  _Atomic int32_t a_fx_chan_out[LE_FX_MAX];
  _Atomic uint32_t a_fx_chan_pan_bits[LE_FX_MAX]; /* -1..1 */
  _Atomic uint32_t a_fx_chan_gl_bits[LE_FX_MAX];  /* its gains */
  _Atomic uint32_t a_fx_chan_gr_bits[LE_FX_MAX];
  _Atomic uint32_t a_fx_chan_level_bits[LE_FX_MAX]; /* 0..LE_FX_LEVEL_MAX */
  _Atomic int32_t a_fx_chan_rack[LE_FX_MAX]; /* LE_FX_RACK_* bits */
  /* Control-thread-owned shadows of the last successfully PUSHED count/types.
   * a_fx_count / a_fx_type are published by the AUDIO thread when it drains
   * the ring, so the control thread must not read them to decide D-ENSEED
   * re-seeding — with undrained commands they are stale and the seed would
   * clobber user disables or miss recycled slots. The setters read and write
   * these instead (engine_commands.c); never touched by the audio thread. */
  int32_t fx_count_pushed;
  int32_t fx_type_pushed[LE_FX_MAX];
  le_fx_state fx;

  /* Loop-stage wet cache (FX v3 part 2). a_wet is the published cache entry
   * for this lane, or NULL: control-thread single-writer (publish/retract in
   * engine_cache.c, mirroring the fx.plugin[] discipline), audio-thread
   * loaded ONCE per buffer (acquire) and key-checked against the lane's
   * current {a_audio_rev, fingerprint, a_vol_bits, a_len} before any read.
   * a_cache_active is written only by the audio thread: 1 while cached
   * playback is engaged (engages only at the loop boundary; any key mismatch
   * clears it the same buffer — the live fallback). Atomic (relaxed) solely
   * because the control thread reads it for telemetry
   * (le_engine_get_lane_cache's `engaged`) — no ordering is carried, it just
   * keeps the cross-thread read defined and TSan-clean. */
  le_wet_entry* _Atomic a_wet;
  _Atomic int32_t a_cache_active;
  /* Transpose's source renders for this lane (kind 1, #1179): the cache's
   * retained entries, each published the same way as a_wet; the audio
   * thread selects the one whose key is the track's current content key
   * (a_src_key), every buffer. */
  le_wet_entry* _Atomic a_src[LE_SRC_CANDIDATES];
  /* Chain-edit generation: bumped (relaxed fetch_add) by EVERY path that can
   * change this lane's chain fingerprint, so the audio thread's per-buffer
   * cache check can skip the full fingerprint refold while nothing changed
   * (snapshot_lane_cache refolds run_fp below only when it moved).
   * BUMP SITES — a missed one lets a stale verdict play stale audio, so this
   * list is audited like the a_audio_rev table above: the five lane FX
   * setters in engine_commands.c (type, count, param, enabled,
   * chain_enabled), the lane plugin install/clear (engine_plugin.c),
   * le_lane_reset (engine.c), and the audio thread's LE_CMD_SET_LANE_FX /
   * _FX_COUNT handlers (engine_process.c — covers the raw
   * le_engine_post_command escape hatch that bypasses the setters). Every
   * chain mutation flows through one of those, AFTER its stores: the bump
   * releases them and the audio thread's load acquires, so a refold for a
   * generation it has seen reads that edit's values (#939 review). Safety
   * direction: a spurious bump merely re-verifies the fingerprint once; only
   * a MISSING bump is a bug. */
  _Atomic uint32_t a_fx_gen;
  /* Audio-thread-LOCAL: the live Pre chain's run (#939, le_chain_run) and
   * the key it is playing: content, volume, length and Pre fingerprint, as
   * the print's key names them. snapshot_lane_cache compares the key with
   * run_* each buffer, restarts the run on a change and checks a published
   * print against it. The fingerprint is refolded only when run_gen or
   * run_top (the track's loop top, whose lap-grid place a clock LFO print's
   * key folds, #1620) moved,
   * so a cached steady state costs a few relaxed loads instead of a ~40-load
   * FNV refold per buffer. */
  le_chain_run run;
  uint64_t run_fp;
  uint32_t run_rev;
  uint32_t run_vol;
  uint32_t run_gen;
  uint32_t run_top;
  int32_t run_len;
  /* Audio-thread-LOCAL (#1870, le_lane_chain_sleeps): the FX clock frame
   * from which the chain's output has stayed under LE_FX_DRAIN_FLOOR on an
   * EMPTY track, the chain-edit generation (a_fx_gen) that quiet began
   * under, and 1 once the chain has been quiet for its whole tail and
   * stopped running, and the chain's le_fx_chain_quiet_frames for that
   * generation (0 until it is first needed). */
  uint32_t fx_quiet_since;
  uint32_t fx_quiet_gen;
  int32_t fx_asleep;
  int32_t fx_quiet_need;
} le_lane;

/* Bumps a lane's chain-edit generation (see a_fx_gen above). Both threads
 * bump: control setters and the audio-thread ring handlers. */
static inline void le_lane_fx_gen_bump(le_lane* ln) {
  atomic_fetch_add_explicit(&ln->a_fx_gen, 1u, memory_order_release);
}

/* One hardware input's live monitor (engine-level, one slot per input).
 *
 * When a_enabled, the input's live sample runs through ONE non-destructive effect
 * chain (stageless, on its own `fx` state) at a_vol_bits, routed to the output
 * channels a_output_mask selects unless a_muted. An empty chain (a_fx_count == 0)
 * is the clean (dry) path — there is no special-case dry concept. The monitored
 * signal is NEVER recorded and is independent of all track state, so an input can
 * be monitored whether or not any track records or plays it. Input-level enable
 * gates the whole input (and honours loopback exclusion + the latency-measurement
 * suppress/restore). The engine takes NO record-time snapshot of this chain —
 * the host (LooperRepository) is the sole record-time snapshot authority and
 * pushes lane FX through the command ring itself (see le_engine_set_lane_fx).
 *
 * Enable flags: the same two-level pair as le_lane's (per-slot a_fx_enabled +
 * a_fx_chain_enabled, both default 1), with the same effective-bit snapshot,
 * ~LE_FX_ENABLE_RAMP_MS crossfade, and no-tail-spill bypass contract [B7]. */
typedef struct le_monitor_input {
  _Atomic int32_t a_enabled;      /* 0/1 live monitoring on for this input */
  _Atomic uint32_t a_output_mask; /* output channels the monitor plays to */
  _Atomic uint32_t a_vol_bits;    /* monitor gain (float bits, 0..1) */
  _Atomic uint32_t a_pan_bits;    /* monitor pan (float bits, -1..1) */
  _Atomic uint32_t a_pan_gl_bits; /* its gains, see le_lane */
  _Atomic uint32_t a_pan_gr_bits;
  _Atomic int32_t a_muted;        /* 0/1 monitor mute */
  _Atomic uint32_t a_peak_bits;   /* block peak of what it routes, 0..1 */
  _Atomic uint32_t a_fx_recipe_revision; /* callback-applied structural recipe */
  _Atomic int32_t a_fx_count;
  _Atomic int32_t a_fx_type[LE_FX_MAX];
  /* float bits, 0..1: this owner's row of le_engine.fx_param_store, set once
   * by le_engine_create. Out of line so the parameter width (32 since #887
   * part 4) does not move the fields after it. */
  _Atomic uint32_t (*a_fx_param)[LE_FX_PARAMS];
  le_fx_slot_meta* fx_meta; /* its row of le_engine.fx_slot_meta */
  _Atomic int32_t a_fx_enabled[LE_FX_MAX]; /* per-slot enable (default 1) */
  _Atomic int32_t a_fx_chain_enabled;      /* whole-chain enable (default 1) */
  /* Per-entry channel handling and level (slice 3e), published like the
   * params: plain atomics the audio thread caches once per buffer. Defaults
   * are stereo in, stereo out, unity gains and unity level, which the audio
   * thread reads as "nothing to do" (le_fx_state.chan_any). */
  _Atomic int32_t a_fx_chan_in[LE_FX_MAX];
  _Atomic int32_t a_fx_chan_out[LE_FX_MAX];
  _Atomic uint32_t a_fx_chan_pan_bits[LE_FX_MAX]; /* -1..1 */
  _Atomic uint32_t a_fx_chan_gl_bits[LE_FX_MAX];  /* its gains */
  _Atomic uint32_t a_fx_chan_gr_bits[LE_FX_MAX];
  _Atomic uint32_t a_fx_chan_level_bits[LE_FX_MAX]; /* 0..LE_FX_LEVEL_MAX */
  _Atomic int32_t a_fx_chan_rack[LE_FX_MAX]; /* LE_FX_RACK_* bits */
  /* Control-thread-owned pushed-count/type shadows (see le_lane). */
  int32_t fx_count_pushed;
  int32_t fx_type_pushed[LE_FX_MAX];
  /* The chain's own clock and tempo (le_fx_time): it runs as a job, on a
   * worker or inline, after the callback's first frame loop (#1515). */
  le_fx_time fx_time;
  le_fx_state fx;
} le_monitor_input;

/* Instrument bus capacity in FRAMES (#1197): each channel of an instrument
 * slot's stereo bus holds one device callback's worth of frames. 8192
 * comfortably exceeds any real device/backend period (64-4096 typical); a
 * larger block (only the native tests' synthetic mega-blocks ever exceed
 * this) leaves the instrument sources silent for that block (RT-safe, no
 * allocation). */
#define LE_INST_BUS_FRAMES 8192
/* An instrument bus is a stereo pair (SEG-109 P1): two planes, left then
 * right, of LE_INST_BUS_FRAMES each. */
#define LE_INST_BUS_CHANNELS 2

/* A bus-stage effect chain owner (FX v3 part 1b): the exact chain block shape
 * of le_lane / le_monitor_input — published config atomics, the two-level
 * enable pair, the control-thread pushed shadows, and the chain's own DSP
 * state — with no routing/volume/mute of its own (the owner's context supplies
 * those). Two instances exist:
 *
 * - le_track.bus — the TRACK-stage chain (D-TRACKROUTE): when non-empty, the
 *   track's audible lanes sum into one stereo pair, this chain runs ONCE per
 *   frame on it, and the wet result routes via the union of those lanes'
 *   enabled output masks. When EMPTY (a_fx_count == 0, the default and the
 *   migration state) the per-lane routing path is bit-identical to the
 *   pre-part-1b engine — the accumulator never engages. Topology keys off
 *   EMPTINESS, not enabled: a non-empty but chain-disabled chain keeps the
 *   bus topology (part 1a's bypass makes it dry), so a stomp toggles DSP,
 *   never routing.
 *
 * - le_engine.outputs[k].fx — output bus k's chain (slice 3b): runs on
 *   everything summed onto the pair (2k, 2k + 1), tracks, monitors and the
 *   click alike, after mix_monitors_frame and click_frame and before the
 *   bus's level, Mono/balance and mute; the global master gain and limiter
 *   (master_bus_frame) follow. Bus 0's chain is the app's Master insert.
 *
 * Both default empty with every enable flag 1, so old sessions and fresh
 * engines behave identically (dry). Enable flips are direct atomic stores
 * (work while stopped), exactly like the lane/monitor owners'. */
typedef struct le_fx_bus {
  _Atomic uint32_t a_fx_recipe_revision; /* callback-applied structural recipe */
  _Atomic int32_t a_fx_count;
  /* Leading Pre entries (slice 3e), the le_lane split at bus scope. Only the
   * TRACK instance uses it: a whole track's Pre run is rendered over the
   * combined material of its parts and swapped in at the track's loop top,
   * exactly as a lane's is over its own dry pool. The output-bus and All
   * tracks instances keep 0 — those stages process a sum computed live and
   * have no dry original to render from, so the accepted design omits the
   * control there. */
  _Atomic int32_t a_fx_pre_count;
  _Atomic int32_t a_fx_type[LE_FX_MAX];
  /* float bits, 0..1: this owner's row of le_engine.fx_param_store, set once
   * by le_engine_create. Out of line so the parameter width (32 since #887
   * part 4) does not move the fields after it. */
  _Atomic uint32_t (*a_fx_param)[LE_FX_PARAMS];
  le_fx_slot_meta* fx_meta; /* its row of le_engine.fx_slot_meta */
  _Atomic int32_t a_fx_enabled[LE_FX_MAX]; /* per-slot enable (default 1) */
  _Atomic int32_t a_fx_chain_enabled;      /* whole-chain enable (default 1) */
  /* Per-entry channel handling and level (slice 3e), published like the
   * params: plain atomics the audio thread caches once per buffer. Defaults
   * are stereo in, stereo out, unity gains and unity level, which the audio
   * thread reads as "nothing to do" (le_fx_state.chan_any). */
  _Atomic int32_t a_fx_chan_in[LE_FX_MAX];
  _Atomic int32_t a_fx_chan_out[LE_FX_MAX];
  _Atomic uint32_t a_fx_chan_pan_bits[LE_FX_MAX]; /* -1..1 */
  _Atomic uint32_t a_fx_chan_gl_bits[LE_FX_MAX];  /* its gains */
  _Atomic uint32_t a_fx_chan_gr_bits[LE_FX_MAX];
  _Atomic uint32_t a_fx_chan_level_bits[LE_FX_MAX]; /* 0..LE_FX_LEVEL_MAX */
  _Atomic int32_t a_fx_chan_rack[LE_FX_MAX]; /* LE_FX_RACK_* bits */
  /* Control-thread-owned pushed-count/type shadows (see le_lane). */
  int32_t fx_count_pushed;
  int32_t fx_type_pushed[LE_FX_MAX];
  le_fx_state fx;
} le_fx_bus;

/* One output destination (slice 3b): see le_engine_set_output_level. The
 * balance gains are precomputed like a lane's pan gains. */
typedef struct le_output_bus {
  _Atomic uint32_t a_level_bits;   /* 0..1, default 1 */
  _Atomic int32_t a_muted;         /* 0/1 */
  _Atomic int32_t a_mono;          /* 0/1 */
  _Atomic uint32_t a_balance_bits; /* -1..1 */
  _Atomic uint32_t a_bal_gl_bits;  /* the balance's gains (le_pan_gains) */
  _Atomic uint32_t a_bal_gr_bits;
  le_fx_bus fx;
  /* The non-finite guard (SEG-73, output_bus_guard_end). a_fault_count is
   * le_snapshot.output_fault_count. The waits (audio thread) are the frames
   * left before the guard may again count a bad sample, or reset effects. */
  _Atomic uint32_t a_fault_count;
  int32_t fault_wait;
  int32_t reset_wait;
} le_output_bus;

/* The output bus a performance capture reads (engine_commands.c): the first
 * bus with an enabled channel, out_ch = its enabled channel(s) ([1] == -1
 * for one). Returns the channel count (0: nothing enabled). */
int le_perf_first_enabled_pair(le_engine* e, int32_t out_ch[2]);

/* The sources a performance capture records, as le_perf_arm would freeze
 * them now (engine_commands.c, #1805): `heard`, each one recorded as its
 * monitor plays it (monitored, on the device or an instrument with a patch,
 * not a loopback channel); `raw`, each one recorded raw (every device input
 * channel that is not loopback, and every instrument with a patch, whatever
 * the monitor). */
void le_perf_capture_sets(le_engine* e, uint64_t* heard, uint64_t* raw);

/* What one history entry represents. */
typedef enum {
  LE_HIST_LAYER = 0, /* a retired overdub pass, named by its pool slot */
  LE_HIST_CLEAR = 1, /* a clear restore point: everything needed to put the
                      * track back as it was (#219). Pushed ON TOP of the
                      * layers it erased, which stay peelable after a restore. */
  LE_HIST_PEEL = 2,  /* a Peel (#1164): on the undo stack, the image Peel
                      * removed (the former live slot) plus `skipped`; on the
                      * redo stack a marker with slot -1 that re-peels. */
  /* 3 was a loop-close restoration commit (#697), removed with the
   * restoration; the code stays unallocated so an old Session can never be
   * misread. */
  LE_HIST_LENGTH = 4, /* a length edit (#1168): `slot` holds the image to put
                       * back, `len` its length and `start` where its frame 0
                       * sits in the live image. Undo/Redo re-apply it through
                       * LE_CMD_SET_LENGTH; Peel never crosses it. */
  LE_HIST_BOUNCE = 5, /* a Bounce (#1202): the whole track as it was on the
                       * other side of the bounce — image (slot, -1 for none),
                       * length, state, mutes, Fade, direction and segment
                       * origin — filed on the undo stack by the bounce and on
                       * the redo stack by its undo. Only le_engine_bounce_
                       * recover moves it (plain Undo/Redo refuse it), Peel
                       * stops at it, and a saved Session never carries it:
                       * export cuts the history at it on both sides. */
} le_hist_kind;

/* One entry on a track's undo/redo history (control-thread-owned). A bare pool
 * index cannot say what it represents, which is why this is a tagged struct:
 * a LAYER entry needs only its slot, while a CLEAR restore point also carries
 * the transport state to put back. The payload fields are meaningless (and left
 * zero) on a LAYER entry. */
typedef struct {
  int32_t kind; /* le_hist_kind */
  int32_t slot; /* the pool slot this entry names — for CLEAR, the pre-clear
                 * live slot, pinned against reuse until the entry dies */
  int32_t len;        /* CLEAR: pre-clear track length in frames */
  int32_t span;       /* CLEAR, and the base take an undo to empty filed for
                       * redo: the loop length the take counted its laps
                       * against when the track emptied (le_track_lap,
                       * SEG-211); 0 without a shared loop. le_track.a_back_lap
                       * is what that length has become since. */
  int32_t state;      /* CLEAR: pre-clear state (PLAYING / STOPPED) */
  int32_t anchor;     /* CLEAR, and the base take an undo to empty filed for
                       * redo: the take's anchor (le_track_anchor, #854) */
  int32_t master_len; /* BOUNCE: the master to re-establish when installing
                       * this side re-clocks the rig, else 0 */
  uint32_t muted_mask; /* CLEAR: pre-clear per-lane mute bits (bit l = lane l) */
  uint32_t clear_generation;
  float fade_amount; /* stationary amount at the callback Clear boundary */
  int fade_ready;
  int32_t skipped; /* PEEL: how many PEEL entries sat above the LAYER this
                    * peel consumed. On the undo stack they lie directly
                    * beneath the PEEL; one that is given up is not counted
                    * any more (le_undo_remove). Undo re-inserts that LAYER
                    * `skipped` entries below the PEEL's position, restoring
                    * the exact pre-peel stack. */
  int32_t start; /* LENGTH: the playhead map into `slot`'s image, index
                  * (i - start) mod len for live index i. */
  int32_t retempo; /* LENGTH (SEG-226): applying it keeps the beat count and
                    * derives the tempo again from its length, as a first
                    * take's close does; 0 keeps the tempo (a length edit).
                    * Never saved with a Session (le_export_window). */
  /* BOUNCE (#1202) only, besides len/state/master_len/muted_mask/fade_amount:
   * the Sync divisor, the read direction, the segment origin, and the
   * bounce's group (one per bounce). A Bounce with Clear sources (Part 4b)
   * files each source it cleared as a CLEAR with the same group_id, and that
   * CLEAR keeps its direction too. While group_id is set, only
   * le_engine_bounce_recover moves the entry; le_bounce_groups_settle zeroes
   * it on a CLEAR whose group can no longer move whole. */
  int32_t divisor;
  int32_t reversed;
  uint32_t group_id;
  /* #1707: the edit's place in the engine's history order, stamped by
   * le_stamp_history once the entry is on the undo stack (0 before that).
   * le_redo_push zeroes it, so an edit that is undone and redone counts as
   * new when it comes back. With layer_seq it fills the word before
   * start_iter, so the entry, and every track's stacks, keep their size. */
  int32_t seq;
  int32_t layer_seq; /* PEEL: the consumed LAYER's seq, which its undo gives
                      * back to the re-inserted LAYER */
  uint64_t start_iter;
  /* BOUNCE only (SEG-212): the side's place in a song whose tempo changes.
   * `lap` is the loop length it counts its laps against (le_track_lap), 0
   * without a shared loop. For an empty side it is the a_back_lap of the take
   * cleared before the Bounce. `over_lap` and `over_clock` are the lap of the
   * take installed in its place and the clock at that moment, 0 when that
   * was an empty track: that take is live again whenever this entry is the
   * next one, so its lap then and now tells what moved in between
   * (le_bounce_side_lap). rec_len and rec_bpm are the recorded reference
   * (le_tempo_latch) when this side was filed. */
  int32_t lap;
  int32_t over_lap;
  int32_t over_clock;
  int32_t rec_len;
  float rec_bpm;
  /* BOUNCE only: the sources Clear sources cleared (bit per track, never the
   * destination's), and what its Redo must know (the flags below). A grouped
   * CLEAR uses LE_BOUNCE_SOLOED and LE_BOUNCE_SOURCE alone, and keeps them
   * when its group ends. */
  uint16_t members;
  uint16_t bounce_flags;
  /* BOUNCE and a grouped CLEAR: the read head's origin on the shared clock, so
   * a take turned or sped up mid-loop returns where it sat against the rest;
   * and the take's Transpose, in semitones. */
  double head_origin;
  int32_t transpose_st;
  /* BOUNCE of an import (SEG-225), both sides: the tempo the player had set and
   * the import's bars replaced, else 0. In what was the struct's tail padding. */
  float set_bpm;
} le_hist_entry;

#define LE_BOUNCE_CLEARS 1u      /* Clear sources: the result takes over */
#define LE_BOUNCE_WRAP 2u        /* the render folded its tails (Wrap) */
#define LE_BOUNCE_DEST_SOURCE 4u /* the destination was one of the sources */
#define LE_BOUNCE_SOLOED 8u      /* this side's track was soloed */
#define LE_BOUNCE_IMPORT 32u     /* an audio file's import (SEG-225) */
#define LE_BOUNCE_SOURCE 16u     /* a CLEAR a Bounce made of a source: it keeps
                                  * the take's direction, Transpose and origin,
                                  * which an ordinary Clear drops */

/* Keep it an initializer rather than member assignments: aggregate init
 * zero-fills members it does not name. The CLEAR restore point (#219) adds
 * exactly such members, and a LAYER entry must carry them as zeroes rather than
 * whatever was on the stack — with plain assignment they would read garbage. */
static inline le_hist_entry le_hist_layer(int32_t slot) {
  le_hist_entry e = {LE_HIST_LAYER, slot};
  return e;
}

/* One looper track: a multi-lane container that owns the transport, the shared
 * latency-compensated write head, and one undo span across all its lanes.
 *
 * Recording is track-addressed and fans out to every active lane (each captures
 * its own input clean); playback sums all active lanes. The undo span uses the
 * SAME pool slot indices across every lane in lockstep, so the track owns the
 * stacks and the lanes own only the buffers. */
/* le_track::park's flag (#1782); its low LE_MAX_LANES bits are lanes. */
#define LE_PARK_ARMED 0x80000000u

/* le_track::pending_trigger and LE_CMD_ARM's: the take waits for the external
 * clock (#1228 Part 5). */
#define LE_ARM_CLOCK 2

/* The chunks an undo layer is filled by (le_track.dub_map), and the fold
 * where a dub gets ahead of it (le_engine.fold_map): 256 frames, so one save
 * is a kilobyte per lane, and the maps of a loop of many minutes stay a few
 * kilobytes. */
#define LE_DUB_CHUNK_SHIFT 8
#define LE_DUB_CHUNK (1 << LE_DUB_CHUNK_SHIFT)

/* How many chunks [len] frames take, the last one short, and how many words
 * their map takes. */
static inline int32_t le_dub_chunks(int32_t len) {
  return len > 0 ? (len - 1) / LE_DUB_CHUNK + 1 : 0;
}
static inline size_t le_dub_map_words(int32_t len) {
  return ((size_t)le_dub_chunks(len) + 31u) / 32u;
}
static inline int le_dub_map_has(const _Atomic uint32_t* map, int32_t chunk) {
  return (int)((atomic_load_explicit(&map[chunk >> 5], memory_order_relaxed) >>
                (chunk & 31)) & 1u);
}
/* The callback alone writes a map. */
static inline void le_dub_map_add(_Atomic uint32_t* map, int32_t chunk) {
  _Atomic uint32_t* const word = &map[chunk >> 5];
  atomic_store_explicit(
      word,
      atomic_load_explicit(word, memory_order_relaxed) | 1u << (chunk & 31),
      memory_order_release);
}
/* The writer of a performance's images may still look at the map of a shadow
 * that an image was read from before. */
static inline void le_dub_map_fill(_Atomic uint32_t* map, int32_t len,
                                   uint32_t word) {
  const size_t words = le_dub_map_words(len);
  for (size_t w = 0; w < words; ++w) {
    atomic_store_explicit(&map[w], word, memory_order_relaxed);
  }
}
/* Marks the chunks from [first] up to [end], which the layer has now. A
 * performance's image may be read from live meanwhile (engine_image.h): who
 * sees what the pass writes there next sees the marks too. */
static inline void le_dub_map_saved(_Atomic uint32_t* map, int32_t first,
                                    int32_t end) {
  for (; first < end; ++first) le_dub_map_add(map, first);
  atomic_thread_fence(memory_order_seq_cst);
}

/* The shadows a track can have posted, and the ones besides that an image still
 * needs (le_track.image_pins). */
#define LE_DUB_POSTED_MAX 4
#define LE_IMAGE_PINS 4
/* Those, and the one that le_track.a_first_saved names. */
#define LE_DUB_SAVES (LE_DUB_POSTED_MAX + LE_IMAGE_PINS + 1)

#define LE_CUT_SEEN 1u  /* the callback applied it */
#define LE_CUT_PASS 2u  /* an overdub or its layer was under way */
#define LE_CUT_WHOLE 4u /* and a_cut_saved has all that it wrote over */
#define LE_CUT_SAVED 8u /* some of which is in a_cut_saved by then */
#define LE_CUT_RUNS 16u /* the performance's Stop: the overdub goes on */
#define LE_CUT_SHIFT 5

/* A posted shadow as the thread that writes a performance's images reads it
 * (engine_image.h). */
typedef struct le_dub_saved {
  /* Callback: lane 0's buffer that the pass writes, and the chunks of it that
   * the shadow holds: its clean takes, and its heard images, which the block's
   * post-pass copies later. [from] comes after the map was cleared for the
   * pass, so who reads it first sees no chunk of another loop. */
  _Atomic(const float*) from;
  _Atomic uint32_t* map[2];
  /* Control, before it posts the shadow. */
  _Atomic int32_t slot;
  _Atomic(const float*) buf[LE_MAX_LANES][LE_IMAGE_BUFFERS];
} le_dub_saved;

/* The Sync fold (SEG-200): what is still to do to bring a take the
 * phase-locked head wrote past its length into that length, as a fixed
 * multiple's write head would have wrapped it, and to lay what was played past
 * the length over its start as an overdub (SEG-276). It runs in bounded runs
 * (le_fold_step), in the order playback and the dub's write head reach the
 * destinations.
 *   left      destination positions still to visit (0: no fold);
 *   q         the next destination position, in [0, len);
 *   len       the take's length L;
 *   src0      the take's first frame's index (record_start - offset);
 *   kept      how many of the take's frames L keeps (<= L);
 *   wrap      the write head's own wrap (a fixed multiple's), 0 for none;
 *   slot      the live slot it moves within;
 *   shadow    the slot that gets the take alone, the overdub's undo layer
 *             (-1: none);
 *   extra     how many frames were played past L and are kept (0: none);
 *   from      the first of them the overdub holds: the ones before it lie in
 *             the take, where the latency offset left its start unwritten;
 *   fade      frames of the overdub's fade in, and out unless `on`;
 *   on        a dub goes on from the overdub's end, so that is not faded;
 *   seam      frames of the take's head that its continuation fades into
 *             (#728), 0 for none. */
typedef struct le_fold {
  int32_t left;
  int32_t q;
  int32_t len;
  int32_t src0;
  int32_t kept;
  int32_t wrap;
  int32_t slot;
  int32_t shadow;
  int32_t extra;
  int32_t from;
  int32_t fade;
  int32_t on;
  int32_t seam;
} le_fold;

typedef struct le_track {
  _Atomic uint32_t a_gain_bits; /* independent whole-track playback gain */
  le_fade fade; /* callback-owned; never changes saved Mixer gain */
  float fade_sample;
  uint64_t fade_generation;
  _Atomic uint64_t a_fade_revision, a_fade_generation;
  _Atomic uint32_t a_fade_amount, a_fade_target, a_fade_seconds;
  le_fade_image fade_cache; /* sole control reader's coherent cache */
  uint64_t fade_cache_revision;
  le_lane lanes[LE_MAX_LANES];

  /* This track's own level: every lane summed, not lane 0's (#655).
   *
   * The snapshot used to report lanes[0]'s rms/peak as the TRACK's, so a
   * track playing several layers was metered by whichever one happened to be
   * lane 0 -- and read near-silent whenever that lane was quiet or cleared
   * while the others carried the loop. Written once per block by the audio
   * thread beside the per-lane figures; float bit patterns, like every other
   * meter here. */
  _Atomic uint32_t a_trk_rms_bits;
  _Atomic uint32_t a_trk_peak_bits;
  /* Post-fader stereo block peaks (accepted design, slice 3): what the
   * track sends to the outputs per side, after volume, pan and its chain.
   * Audio thread writes, snapshot reads. */
  _Atomic uint32_t a_trk_peak_l_bits;
  _Atomic uint32_t a_trk_peak_r_bits;
  /* Solo (slice 3): 0/1, published by the ring handler. See
   * le_engine_set_track_solo. */
  _Atomic int32_t a_solo;
  struct le_prepared_fx* pending_fx; /* immutable until arm resolves */
  _Atomic uint32_t a_pending_image_revision;
  le_record_image pending_image; /* callback-owned frozen arm context */
  /* Callback-owned initial shadow for an image-aware deferred fresh capture;
   * zero means none, otherwise pool slot + 1. Control retains it in the
   * outstanding set until retirement or an ordered fresh-start/clear reclaim. */
  int32_t pending_capture_shadow;
  _Atomic uint32_t a_image_revision;
  /* This track's own playhead (le_track_snapshot.position_frames): the mixer's
   * read index for the last frame of the block, or the write head while
   * RECORDING. Published once per block beside the level above. */
  _Atomic int32_t a_play_pos;
  /* The take in flight (le_track_snapshot.capture_frames and
   * capture_target_frames, #1936): published once per block beside
   * a_play_pos, 0 unless RECORDING. */
  _Atomic int32_t a_capture_frames;
  _Atomic int32_t a_capture_target;
  /* The engine frame (mod 2^32) the track's current lap began at, published
   * by the audio thread while it plays or overdubs a forward lap at an
   * integral rate, whenever it moves (a lap top, a launch, a relaunch). The
   * wet cache renders and keys a clock LFO's print against it, so the print
   * reproduces the live LFO's phase (#1620). [top_clock] is the audio
   * thread's own copy, so it stores only on a change. */
  _Atomic uint32_t a_top_clock;
  uint32_t top_clock;
  /* Audio-thread-LOCAL lap count (#939): one per wrap while the track
   * sounds; [lap_rp] is the previous frame's index, -1 while silent.
   * bus_run is the track chain's run (le_chain_run), keyed by the
   * whole-track print's key (bus_run_fp, _rev, _len). */
  uint32_t laps;
  int32_t lap_rp;
  int32_t lap_identity; /* the head could play a print on [lap_rp]'s frame:
                         * forward, at 1x, from a whole-sample origin */
  le_chain_run bus_run;
  uint64_t bus_run_fp;
  uint32_t bus_run_rev;
  int32_t bus_run_len;
  _Atomic int32_t lane_count; /* Active lanes, release-published after prepared
                               * buffers and routing become callback-owned. */

  /* Track-stage chain (FX v3 part 1b): the chain all this track's audible
   * lanes sum into when it is non-empty — see le_fx_bus's doc for the full
   * D-TRACKROUTE semantics. Not the per-LANE record-route chains above
   * (lanes[l].a_fx_*): those run per lane first; this runs once on their
   * summed stereo bus. */
  le_fx_bus bus;

  /* The whole-track Pre print (slice 3e). a_wet is the published render of
   * this track's COMBINED material — every part's own printed material at its
   * level, mute and pan, summed, through the track's Pre run — or NULL. Same
   * discipline as le_lane.a_wet in every respect: control-thread
   * single-writer, audio-thread loaded once per buffer (acquire) and
   * key-checked before any read, a_cache_active written only by the audio
   * thread, engaged only at the track's loop top.
   *
   * There is deliberately NO generation memo here, unlike a lane's. This
   * key covers the whole combination — every part's chain, level, pan and
   * mute, the part count, and the track's own Pre run — so a memo would need
   * a bump on some fifteen setters, and a single missed one would let the
   * audio thread keep a stale verdict and play a render that no longer
   * describes the track (a muted part still sounding is the shape of that
   * bug). The key is refolded every buffer instead, and the refold is gated
   * on a_track_wet being non-NULL: a track with no published print — every
   * track until something is put on its Pre run — costs one relaxed load. */
  le_wet_entry* _Atomic a_track_wet;
  _Atomic int32_t a_track_cache_active;

  /* Control-thread-owned undo/redo stacks, shared by all lanes (the same slot
   * index names the snapshot in every lane). Layers arrive on the undo stack via
   * LE_EVT_LAYER_RETIRED events the audio thread emits at each completed overdub
   * pass (see the dub_* capture state below). */
  le_hist_entry undo_stack[LE_POOL_SLOTS];
  int undo_count;
  le_hist_entry redo_stack[LE_POOL_SLOTS];
  int redo_count;

  /* ---- per-pass layer capture (audio-thread-local unless noted) ----
   *
   * An overdub writes the live slot in place, and each pass leaves one undo
   * layer: the loop as it was when the pass began. The layer is a shadow slot
   * (the same slot index on every lane) filled by chunks of LE_DUB_CHUNK
   * frames, and a map keeps which chunks it holds. The first write a pass
   * makes in a chunk copies the whole chunk live -> shadow before it changes
   * it (le_dub_guard). So a chunk the shadow does not hold is one the pass has
   * not written, live still has it as the pass found it, and the shadow can
   * get it from there at any time. None of this depends on where the write
   * head goes: a Stop, a Play or another Record may move it anywhere.
   *
   * Two layers can be in flight. `dub_slot` is the running pass's, and
   * `dub_retire_slot` the one on its way out: its pass is over, the chunks it
   * misses are copied a few per block (le_dub_fill), and once it holds them
   * all it goes to the control thread, which stacks it as an undo step. A
   * Record that comes meanwhile starts a pass of its own on the spare. */
  int32_t dub_slot;         /* the running pass's shadow slot (-1 = none) */
  /* The chunks dub_slot and dub_retire_slot hold, one bit each. */
  _Atomic uint32_t* dub_map;
  _Atomic uint32_t* dub_retire_map;
  le_dub_saved dub_saves[LE_DUB_SAVES];
  _Atomic uint8_t a_dub_save_of[LE_POOL_SLOTS]; /* a shadow's in dub_saves */
  /* The first shadow that a pass saved into since control set it to NULL: of
   * all that come after, it holds every chunk first. */
  _Atomic(le_dub_saved*) a_first_saved;
  /* What the track played as the callback applied a Clear, or the performance's
   * Stop, while an overdub wrote it (le_dub_cut): its loop, and for what the
   * passes since the last finished one wrote, the shadow of the first of them.
   * a_cut: 0 none, else LE_CUT_* and the results finished by then
   * (perf.a_results) from LE_CUT_SHIFT up. The others are written before it:
   * which loop that was, its length (0: not known any more) and its revision. */
  _Atomic(le_dub_saved*) a_cut_saved;
  _Atomic int32_t a_cut_slot;
  _Atomic int32_t a_cut_len;
  _Atomic uint32_t a_cut_rev;
  _Atomic uint32_t a_cut;
  int32_t dub_spare; /* next shadow, pre-posted by control (-1 = none) */
  /* The one after it: both come during a pass that runs without a shadow, when
   * two passes ended between two polls (-1 = none). */
  int32_t dub_second_spare;
  /* The three above while no overdub runs or waits to start (SEG-343). Each is
   * its slot plus one in LE_DUB_IDLE_BITS. Who swaps the word for 0 has them:
   * the callback for the next overdub, or control, for which they are buffers
   * again that no step uses. */
  _Atomic uint32_t a_dub_idle;
  int32_t dub_held;  /* how many chunks dub_slot holds: 0 until the pass's
                      * first write */
  int32_t dub_ended; /* 1: the pass dub_slot backed up is over, but its layer
                      * could not leave yet (le_dub_close). What is written
                      * meanwhile merges into it */
  int32_t dub_played; /* 1: a frame of dub_slot's pass was overdubbed. 0: what
                       * it holds so far is the fade of a punch-out at the end
                       * of the lap before (SEG-344) */
  int32_t dub_phase; /* frames written since the last pass boundary; wraps at
                      * dub_len, where the next pass begins */
  int32_t dub_len;   /* pass length (track len), latched at session start;
                      * it cannot change while a layer is in flight */
  int32_t dub_offset; /* record offset latched for the whole dub session, so a
                       * mid-dub offset change cannot tear the pass */
  int32_t dub_retire_slot; /* the layer on its way out (-1 = none) */
  int32_t dub_retire_fade; /* 1: dub_retire_slot's pass is such a fade alone */
  int32_t dub_retire_at;   /* the chunk its fill goes on at; the loop's chunk
                            * count once it holds them all, and then it only
                            * waits for space in the event ring */
  uint32_t dub_gen_audio; /* audio-side mirror of dub_generation: both sides
                           * bump exactly once per applied CLEAR, so they agree
                           * without sharing a variable */
  /* 1 from OVERDUBBING entry until every captured layer has been retired
   * (through tail + fill). Audio stores it; control reads it (acquire after
   * draining the event ring) to queue undo instead of swapping a_live while
   * the audio thread still writes/reads the live buffers. The retire event is
   * pushed BEFORE this clears, so a control thread that drained the ring and
   * still sees 0 knows the undo stack is complete. */
  _Atomic int32_t a_layer_in_flight;
  /* Callback publishes after its last buffer write. With commands_settled,
   * true means no autonomous arm/seam/layer can resume writing this source.
   * Control-side cache copies may then read it until the next command is
   * posted. The single control producer cannot post during its own copy. */
  _Atomic int32_t a_cache_source_readable;
  /* Published with it: the callback is still writing the live slot (a
   * punch-out's fade, a seam capture), whatever the state says. A Record that
   * only waits for its boundary writes nothing (SEG-50). */
  _Atomic int32_t a_image_writing;

  /* ---- control-thread-owned undo bookkeeping ---- */
  int32_t outstanding_slots[LE_DUB_POSTED_MAX]; /* shadow slots posted, not yet retired */
  /* The shadow slot, plus one, that the take was given ahead
   * (le_capture_may_overdub); 0 for none. */
  int32_t ahead_slot;
  /* A Bounce install in flight (#1202), until its outcome is filed. Every
   * other history motion on the track waits for it (LE_ERR_NOT_READY); see
   * le_bounce_busy for why no slot can be taken on the track meanwhile. */
  struct le_bounce_bundle* bounce_inflight;
  int outstanding_count;
  int queued_undo;   /* undo taps deferred until the in-flight layer retires,
                      * or the Clear they take back has applied */
  /* An undo's overdub punch-out has been posted and not yet applied.
   *
   * LE_CMD_RECORD does not bump a_state_acks, so le_effective_state cannot
   * see it: a second tap inside the same audio block would read OVERDUBBING
   * again and post a second RECORD, which the audio thread applies as a
   * punch back IN. This latch makes the punch-out idempotent for the length
   * of that window. Cleared by the event drain once the track is no longer
   * overdubbing, and by a deliberate punch-in. */
  int dub_punch_out_posted;
  int32_t empty_len; /* len to restore on redo-from-empty (0 = none) */
  /* control: a user clear posted on a CAPTURING track. The restore point
   * needs the length the finalize decides, so it is filed when
   * the Clear mailbox completes; until then the stack keeps the erased
   * take's layers and `clear_restore_slot` names the live slot they and the
   * frozen take share (kept allocated). A fresh capture drops the pending
   * point with the history (le_drop_clear_history). */
  /* callback: the source the derived stem reproduces (#1143). `perf_source_slot`
   * is the lane-0 pool slot the stem currently follows (-1 = none: EMPTY, or a
   * material reset since); `perf_source_id` is 0 for snapshot provenance (the
   * arm image, a fresh take) and the staged image id (perf.slot_image) for a
   * callback-applied history image. A slot change under PLAYING/STOPPED looks
   * the new slot up in perf.slot_image and logs 322 (image) or 323/0 (none).
   * `perf_source_state` is the state the renderer last saw (-1 = none yet);
   * the snapshot source logs 323 image 0 on its Stop and Play edges (#1170),
   * and recording leaves it PLAYING, as the renderer sounds a take. */
  uint32_t perf_source_id;
  int32_t perf_source_slot;
  int perf_source_state, perf_source_next_pos;
  int clear_restore_pending;
  int32_t clear_restore_slot;
  uint32_t clear_restore_generation; /* the CLEAR that owns this report */
  /* Callback writes; control makes one bounded coherent copy. Atomic payload
   * fields make concurrent overwrite race-free, including a rejected copy. */
  _Atomic uint32_t a_clear_revision;
  _Atomic uint32_t a_clear_generation;
  _Atomic uint32_t a_clear_fade_amount;
  _Atomic int32_t a_clear_len;
  _Atomic int32_t a_clear_span; /* the take's lap (SEG-211) */
  _Atomic int32_t a_clear_anchor; /* #854 */
  /* control: LE_CMD_CANCEL_TAKE posted and its LE_EVT_TAKE_CANCELLED not yet
   * filed. A clear or a fresh capture in between supersedes the cancel, so
   * the late event must not file a redo slot the track no longer owns. */
  int cancel_pending;
  /* control: the undo depth was held at 0 while a state command that gives
   * the track content (a restore, a resurrect) was in flight — an EMPTY
   * track never shows peelable layers on the wire — and is republished by
   * the drain once the audio thread has applied that command. */
  int depth_republish;
  /* #595: an explicit un-route since the last drain asked for a trailing-lane
   * reclaim. The immediate trim in le_engine_set_lane_input can only reclaim
   * the just-un-routed slot — a sibling un-route pushed in the same audio
   * block is still in the ring and reads as routed, so a burst strands the
   * earlier slots. This flag re-runs the trim from the event drain once the
   * commands have applied and routing is published, so the whole trailing run
   * frees. Set on an accepted explicit un-route; cleared by the first drain
   * that sees every posted routing command published and is not refused (the
   * track captures, or the ring is full). A drain before that, such as the
   * host's snapshot poll, would judge the lanes by their old routing and
   * leaves the flag set (SEG-27). */
  int32_t pending_lane_trim;
  /* Posted-but-unapplied state-flip accounting. UNDO_TO_EMPTY /
   * REDO_FROM_EMPTY / CLEAR change a_state on the audio thread; until they
   * apply, control-side decisions (a record press racing a redo would memset
   * the very buffer redo just made live) must see the POSTED target, not the
   * stale a_state. The audio thread bumps a_state_acks once per applied
   * command; while state_cmds_posted > a_state_acks the effective state is
   * pending_target. Deterministic (ring FIFO), no observation races. */
  int state_cmds_posted;   /* control: state-flip commands pushed */
  int32_t clear_cmd_ack; /* last CLEAR: recovery waits until its clock reset lands */
  int32_t pending_target;  /* control: the last posted command's end state */
  int32_t pending_len;     /* control: the length that command will publish
                            * (0 for a command that empties the track) */
  int32_t pending_master_len; /* control: the master grid that command
                               * re-establishes (0: leaves it as published) */
  int32_t pending_lap;     /* control: the loop length the take it brings back
                            * counts its laps against (0: that master) */
  /* control: the lap the last posted restore places the take on (#854), and
   * that restore's state_cmds_posted ticket: until a_state_acks reaches it,
   * the published a_anchor still reads the empty track's 0. */
  int32_t pending_anchor;
  int pending_anchor_cmd;
  /* Control-only ticket (commands_posted) of the last command whose
   * application empties this track. a_commands_published at or past it proves
   * the callback block that applied it has completed — so no pointer that
   * block, or an earlier one, cached to this track's PCM is still in use
   * (#1146, le_record_impl). The ack alone lands before the block's frames
   * finish. Configure resets it with the command counters. */
  uint64_t empty_command;
  /* The same for the last Record command: before it has applied, a_state and
   * a_layer_in_flight do not show the pass it starts (le_stage_calm). */
  uint64_t record_command;
  /* control: a posted LE_CMD_SET_LENGTH not yet filed (#1168) — 1 + the pool
   * slot it publishes, else 0. It is a state command (state_cmds_posted), so
   * `length_ack` names its acknowledgement; until then every history motion,
   * capture and Clear on the track is refused NOT_READY,
   * which keeps the callback's a_live store from racing them. At the ack the
   * drain files `length_file` per `length_op` if a_length_result is LE_OK. */
  int32_t length_pending;
  int32_t length_op; /* 0 edit, 1 undo of a LENGTH entry, 2 its redo */
  int length_ack;
  /* #730, rec/dub: a take that stopped short of its loop and continued into
   * this session's dub keeps its tail unfaded in the live slot (the dub
   * continues it), but the session's first undo layer is the take alone,
   * followed by silence, so that layer's tail still needs the fade. One past
   * the tail's last sample, or 0 for none. Set by finalize_new_track, applied
   * when the first pass retires (or at a stop, or a reopen revert), and
   * cleared by every new session. It sits here, in the padding before
   * length_file, so adding it moved no other field: the mixer reads the
   * fields after the dub block every frame, and the 8 x 8 lane benchmark is
   * sensitive to where they fall (#1374). */
  int32_t dub_tail_end;
  le_hist_entry length_file;
  _Atomic int32_t a_length_result; /* audio: the verdict, before the ack */
  /* Control: Undo/Redo taps on LENGTH entries that did nothing (published as
   * le_track_snapshot.length_history_refusals; never reset). */
  _Atomic uint32_t a_length_history_refusals;
  /* Audio: free first takes whose close snapped to their own beat (SEG-226;
   * published as le_track_snapshot.take_snaps; never reset). */
  _Atomic uint32_t a_take_snaps;
  _Atomic int32_t a_state_acks; /* audio: state-flip commands applied */
  uint32_t dub_generation; /* bumped on clear; audio mirrors it in handle_clear
                            * and tags retire events, so a stale event from
                            * before a clear is dropped, never re-pushed */

  /* Content revision counter (FX v3 part 2, [R1]): bumped on EVERY event that
   * changes which audio this track's lanes play — the identity half of the
   * wet-cache key. "Which audio" means the mapping from a playback position to
   * a sample: a_live swaps, in-place content writes, and length changes all
   * bump; config that only colors playback (FX params/enabled, volume) is
   * keyed separately (fingerprint + a_vol_bits) and does NOT bump.
   *
   * WHY NOT THE POOL SLOT INDEX: pool slots RECYCLE (LE_POOL_SLOTS above —
   * past the cap the oldest undo layer is evicted and its slot reused, and
   * undo/redo/clear reclaim and re-arm slots freely), so the same slot index
   * names different audio at different times. A cache keyed on slot identity
   * would replay a recycled slot's OLD content as current. Only a
   * monotonically-advancing revision can key "which audio".
   *
   * AUDITED BUMP-SITE TABLE — one row per site, with the thread that bumps.
   * An unaudited content write is a stale-audio bug by definition; any new
   * content-mutation path MUST add a row here and a bump there.
   *
   *   The rule for WHICH thread bumps: the bump lives where the content
   *   actually changes. a_live swaps are control-thread stores (content
   *   changes the instant the store lands), so their bumps are control-side;
   *   state flips and in-place writes apply on the audio thread, so theirs
   *   are audio-side. Both threads bump the one atomic (fetch_add).
   *
   *   event                        | thread  | bumping function
   *   -----------------------------+---------+------------------------------
   *   record finalize (defining)   | audio   | finalize_master
   *   record finalize (later trk)  | audio   | finalize_new_track
   *   loop-seam fold (later trk)   | audio   | mix_tracks_frame (the trailing
   *                                |         | overlap fold, #728 — a head
   *                                |         | rewrite F frames AFTER the
   *                                |         | finalize above, so that row's
   *                                |         | bump does not cover it. The
   *                                |         | defining master's fold needs
   *                                |         | no row: finalize_master_xfade
   *                                |         | folds and THEN finalizes, and
   *                                |         | finalize_master bumps.)
   *   entry into OVERDUBBING       | audio   | le_dub_session_start
   *   each ended overdub pass      | audio   | le_dub_close
   *   undo swap (in-track)         | control | le_undo_swap
   *   undo to empty                | audio   | apply_command
   *                                |         | (LE_CMD_UNDO_TO_EMPTY)
   *   redo swap (in-track)         | control | le_engine_redo
   *   redo-from-empty              | control | le_engine_redo (the a_live
   *                                |         | swap; the audio flip follows)
   *   clear                        | audio   | handle_clear
   *   clear-restore (#219)         | control | le_restore_clear (the a_live
   *                                |         | swap; the audio flip follows)
   *   length edit, its Undo/Redo   | audio   | apply_command
   *   (#1168)                      |         | (LE_CMD_SET_LENGTH: a_live,
   *                                |         | length and clock in one drain;
   *                                |         | the one audio-side a_live
   *                                |         | store, fenced by length_pending)
   *   session load (import)        | control | le_engine_import_track_lane
   *   session load (layered)       | control | le_engine_finalize_history
   *                                |         | (covers le_engine_import_layer:
   *                                |         | layers fill while EMPTY and
   *                                |         | publish only at finalize)
   *
   *   STRUCTURAL NOTE: every control-side row that re-points a_live (the
   *   undo/redo swaps, redo-from-empty, clear-restore, layered finalize)
   *   funnels through le_track_publish_live (engine_core.h), which performs
   *   the swap and the bump as one motion — new history features must use it
   *   rather than hand-rolling the a_live store loop.
   *
   * Overdub coverage: the OVERDUBBING-entry bump lands in the same command
   * drain that flips the state, BEFORE the first in-place write of that
   * block's frame loop, so a control-thread reader that still observes the
   * old revision cannot be reading mid-overdub content; punch-out fade-tail
   * writes are bracketed by a_layer_in_flight (the enqueue gate) and closed
   * out by the bump as the pass closes. Cross-thread: fetch_add release, read
   * acquire — the enqueue copy re-checks the revision after copying (seqlock
   * shape) and the publish step re-checks it again, so a torn copy can never
   * publish. */
  _Atomic uint32_t a_audio_rev;
  /* The content key Transpose's source renders key on (#1179 Part 3a review,
   * M1). It follows a_audio_rev (le_audio_rev_bump stores the new revision)
   * except where the PCM has not changed: a swap to a slot that sounded
   * before (Undo, Redo, Peel, a length edit's or a Bounce's) restores that
   * slot's own key (a_slot_key), so a render made for it is current again
   * and Undo is cache-hot; and a settled take that is cleared or undone to
   * empty keeps its key, so it comes back under it. Keys come from the
   * monotonic revision, or from made_keys for an image that never sounded
   * settled, so a key names one content: a slot's key is recorded only where
   * its PCM is known (swapped out of live; a first pass's pre-image at
   * retire; an image on a stack, by le_engine_export_image_keys) and cleared
   * whenever the slot is handed out for new PCM (track_acquire_slot, session
   * import), so a stale key can never name other audio. A session save tells
   * by these keys whether the images it saved before are still held
   * (SEG-138), so a wrong key there loses a recording. */
  _Atomic uint32_t a_src_key;
  _Atomic uint32_t a_slot_key[LE_POOL_SLOTS];
  /* Control-side: how many keys le_engine_export_image_keys has made. They
   * count in the top half of the range, clear of every revision. */
  uint32_t made_keys;
  /* The keys a take had before its own ending was added to it: its seam fold,
   * or its effects' tail (le_audio_rev_bump_finished). Written by the audio
   * thread as a ring, [finished_next] the next entry, and read by
   * le_engine_export_image_keys, so a session saved before the ending landed
   * still finds the take. An entry lost from the ring only makes it unknown. */
  struct {
    _Atomic uint32_t a_key;
    _Atomic uint32_t a_was;
  } finished[LE_POOL_SLOTS];
  uint32_t finished_next;
  /* Audio-side: the key of the content a fresh overdub session's first pass
   * backs up (its pre-pass image), filed on that pass's shadow at retire;
   * 0 once a later pass of the session runs (its pre-image never sounded
   * settled, so no render can name it). */
  uint32_t pass_key;
  /* Whether the material in a slot has used the tempo (SEG-278): a take or
   * an overdub pass recorded while one was set. Per slot, so an Undo, a Redo
   * or a Clear Undo brings the answer back with its material. The callback
   * writes it where it fills a slot; le_track_timed reads the live one. */
  _Atomic int32_t a_slot_timed[LE_POOL_SLOTS];
  /* Audio-side: the same answer for the content the pass in progress backs
   * up, filed on its shadow at retire (le_file_pass_key). */
  int32_t pass_timed;

  /* Control-side: how many holds (engine_hold.h) read each slot. */
  uint16_t held[LE_POOL_SLOTS];
  /* Control-side: shadows the callback gave back with a part of a loop that an
   * image may need (engine_image.h), and whether the next pass's are kept for
   * the images. */
  int32_t image_pins[LE_IMAGE_PINS];
  int32_t image_pin_count;
  int image_cover;

  _Atomic int32_t a_state;
  _Atomic int32_t a_undo_depth; /* published PEELABLE layer count — see
                                 * le_publish_undo_depth: a cleared track's
                                 * stack is not peelable until its restore point
                                 * is undone, so this reads 0 there */
  _Atomic int32_t a_clear_restore; /* published: 1 when the next undo restores a
                                    * cleared take rather than peeling a layer */
  _Atomic int32_t a_redo_depth;    /* published redo_count */
  _Atomic int32_t a_peel_depth; /* published le_peel_depth: LAYER entries Peel
                                 * can still consume, under a_undo_depth's
                                 * gates (0 on an EMPTY track) — #1164 */
  _Atomic int32_t a_multiple;   /* track length in whole base loops (>= 1) */
  /* Sync division (B3, D16, published): 0 = ordinary (this track's length is
   * `a_multiple` whole base loops, the ubiquitous case); 2 = this track's
   * OWN buffer holds exactly half the primary's length (the only division,
   * SEG-200) and
   * loops at that own (faster) rate, phase-locked to the primary's loop top
   * (a_multiple reads 1, inertly, alongside a nonzero divisor). Set only by
   * finalize_new_track under le_sync_quantize_active; 0 everywhere else, so
   * every mode but an active Sync/Band division is byte-for-byte the
   * pre-B3 seg_base/multiple path (see mix_tracks_frame). */
  _Atomic int32_t a_sync_divisor;
  /* What the published arm waits for (le_track_snapshot.pending_trigger):
   * pending_trigger's value, stored beside a_pending at arm time. Read only
   * while a_pending is 1; -1 before any arm. */
  _Atomic int32_t a_pending_launch; /* published Count-in action, independent of arms */
  _Atomic int32_t a_launch_grace; /* cancellation-only action through the next drain */
  _Atomic int32_t a_pending_trigger;
  _Atomic int32_t a_pending; /* published arm state (1 = waiting for the loop top
                              * to fire a quantized record action); read by the
                              * control thread to reconcile arm vs. fired. */
  /* Published DEFINING-recording length preset (A6, D17): 0 = AUTO, 1..
   * LE_LENGTH_PRESET_MAX_BARS = fixed N bars. Set via LE_CMD_SET_LENGTH_PRESET;
   * read by both threads like a_multiple (audio thread applies it at record
   * start / finalize; control thread's setter validates before pushing). */
  _Atomic int32_t a_length_preset_bars;
  /* Audio-thread-local: the auto-finalize target (in frames) armed for the
   * CURRENT defining take by le_arm_length_preset_target, or 0 when no
   * auto-finalize applies this take (AUTO preset, click off, or click on with
   * no tempo set yet — see the header doc on le_engine_set_track_length_preset
   * for the full matrix). Consumed and reset to 0 by finalize_master. */
  int32_t length_preset_target_frames;
  /* An Auto defining take under an external clock (#1228 Part 3a): a press
   * queued its end to the next whole bar (the target above), and this is
   * the state the press asked for, plus one; 0 when no end is queued. */
  int32_t bar_end_state;
  int32_t pending_record; /* audio-thread-local: a deferred record is armed. */
  int32_t pending_trigger; /* what fires the pending record: 0 = next base-loop
                            * top (quantize), 1 = input level threshold
                            * (sound-activated auto-record), 2 = the external
                            * clock (LE_ARM_CLOCK, #1228 Part 5), 3 = the
                            * Song/Band handoff (#1323). */
  uint32_t arm_seq;        /* the order it was armed in (le_engine.arm_seq) */
  int32_t record_pos; /* audio-thread-local shared write head, driving every
                       * active lane. Defining track: linear frame count. New
                       * track over a master: the absolute phase (segment*base +
                       * position), seeded at press so writes stay phase-locked
                       * to the master loop. */
  /* The lap (le_track_lap) of the take an Undo or Redo would bring back to
   * this EMPTY track (SEG-211). Written by the callback as the track empties,
   * and moved with every change of the shared loop's length that keeps the
   * tempo (le_back_laps_move), so the take returns at its own ratio to the
   * song. An EMPTY track has at most one such take: its clear point or its
   * undone base (an undone Bounce has a_bounce_lap). A new loop replaces it:
   * the take's frames then count against that one. 0 until a shared loop
   * runs. It sits in the padding before start_iter, so it moves no other
   * field (#1374). */
  _Atomic int32_t a_back_lap;
  uint64_t start_iter; /* loop_iteration when this track's recording began,
                        * or a lap at or below 0 with the same residue modulo
                        * the multiple (le_track_anchor_set, #854) */
  /* The take's anchor (le_track_anchor), published once per block for the
   * snapshot (le_track_snapshot.anchor_lap); 0 while EMPTY. */
  _Atomic int32_t a_anchor;
  int32_t record_start; /* record_pos when this capture began, so a fixed-length
                         * track can auto-finalize after exactly K base loops. */
  /* Take identity (#819). take_seq is an audio-thread-local monotonic counter
   * bumped once at every RECORD_START on this track (never reset by a clear —
   * a clear-then-re-record deliberately yields a DISTINCT id, which is the
   * whole point). Each RECORD_END logs the current take_seq in its payload and
   * publishes it to a_settled_take_id, the id of the currently-settled take
   * the snapshot exposes so the disarm manifest can name which take its image
   * belongs to. Both reset to 0 on le_engine_configure (a fresh session), so
   * the first take of any capture is id 1 and pre-arm ids can never collide
   * with during-capture ones (they are strictly smaller). */
  int32_t take_seq;
  _Atomic int32_t a_settled_take_id;
  float od_gain; /* audio-thread-local overdub punch envelope (0..1). Ramps up on
                  * punch-in and down on punch-out so the layered input enters and
                  * leaves the loop buffer without a step discontinuity (a click)
                  * at the punch points / loop seam. Drives the fade-out tail that
                  * keeps writing for a few ms after the track is back in PLAYING.
                  * A Stop ends the writing there and then, so it is 0 on a track
                  * that does not sound. */

  /* Deferred crossfade-finalize of the defining master (audio-thread-local). On
   * the finalize press the master keeps RECORDING `xfade_capture` more frames —
   * the continuation of the performance just past the loop point — into
   * [xfade_len, xfade_len + F). When the count hits 0 that overlap is
   * equal-gain (linear) crossfaded into the loop head so the wrap
   * (xfade_len-1 -> 0) is
   * click-free, and the loop is finalized at exactly xfade_len (length, and so
   * tempo/quantize, are preserved). 0 == not deferring (immediate finalize). */
  int32_t xfade_capture;
  int32_t xfade_len;
  int32_t xfade_end_state;
  /* A first take's close snapped to the beat, its own (SEG-226) or the set
   * tempo's (SEG-321), audio-thread-local, all 0 when not. snap_press: the
   * length the press would have given. snap_at: where a take that had to
   * close before its line had got to (le_take_close_early). snap_end: an
   * early press's beat line, which the take records up to before it closes,
   * with the end state the press, or a Stop after it, asked for. */
  int32_t snap_press;
  int32_t snap_at;
  int32_t snap_cut; /* the beat line the take closes at */
  int32_t snap_end;
  int32_t snap_end_state;

  /* Loop-seam continuity for the takes the deferral above does NOT cover
   * (#728). A NON-defining track (finalize_new_track) gets no crossfade at
   * all today, so its wrap splices two moments a whole lap apart, once per
   * loop cycle, for as long as the take lives. Its finalize arms a trailing
   * overlap capture: the performance keeps being written into
   * [seam_len, seam_len + F) for `seam_capture` more frames and is then folded
   * into the head with the SAME fade length (seam_xfade_frames) and the SAME
   * equal-gain fold (le_seam_fold) the master finalize uses. Unlike the
   * master's deferral the state change is NOT delayed: playback (or overdub)
   * starts on the press exactly as before, and only the buffer is smoothed a
   * few ms later. 0 == nothing in flight. Armed only when the overlap
   * provably fits every live lane buffer (seam_room). */
  int32_t seam_capture;
  int32_t seam_len;

  /* The Sync fold (SEG-200, SEG-276), audio-thread-owned: see le_fold. It
   * holds a_layer_in_flight until it is done, so nothing reads or edits the
   * half-moved slot. fold_owns_flight: the fold set that flag, not a dub
   * session. */
  le_fold fold;
  int32_t fold_owns_flight;
  /* Frames of the running dub session's first pass that the fold laid down:
   * the part of the take past its length (SEG-276). The fold fills that
   * pass's whole shadow, so its map only marks what the dub wrote after them.
   * 0 for a session without. */
  int32_t dub_fold;
  /* Frames a quantized finish that rounds back cut from the running capture:
   * the heads are that far past record_pos when it finalizes. */
  int32_t capture_cut;
  /* The fold a Clear or an Undo stopped with the take it moves (SEG-267),
   * and the shadow it fills. Written by the audio thread before the command's
   * acknowledgement; the control thread finishes it before it files the way
   * back (le_fold_finish_held). */
  le_fold held_fold;

  /* Audio-thread-owned shadow of a_state as of the previous frame that ran
   * mix_tracks_frame, used ONLY to spot the edge out of sounding (slice 3e).
   * The engine has no single place a track stops — a stop press, a finalize,
   * a clear and a Cut all land here — so the edge is watched rather than
   * hooked, and every one of them takes the lane Pre slots' tails with it.
   * Zero-initialized to LE_TRACK_EMPTY, which is also a fresh track's state,
   * so a freshly created engine sees no edge. Never read by control. */
  int32_t proc_prev_state;

  /* A Bounce over a sounding destination (#1202, review M1 of Part 4a): the
   * callback stops the track as a Stop does and holds the bundle here while
   * the old chains' tails drain, then installs it once the track's output
   * has been quiet for a delay ring's length (or after
   * LE_BOUNCE_TAIL_MAX_SECONDS). Audio-thread owned; cleared with the
   * bundle by le_bounce_abandon_all when the audio thread is stopped. */
  struct le_bounce_bundle* bounce_parked;
  int32_t bounce_park_slot;  /* the receipt slot the outcome goes to */
  int64_t bounce_park_left;  /* frames before the install is forced */
  int64_t bounce_park_quiet; /* consecutive quiet output frames */

  /* Free/Song mode (B2b + B4, index Architecture §4): this track's OWN loop
   * clock, structurally identical to (and reusing) the master's
   * le_loop_clock — length 0 means "not yet established", exactly like
   * e->clock before the first defining recording. B4: Song mode's
   * "independent lengths, no primary, no shared grid obligation" transport
   * (song-mode-spec.md §2) is structurally IDENTICAL to Free's, so B4
   * reuses this same machinery outright rather than inventing a parallel
   * one — every gate below was broadened from a single `mode == FREE` check
   * to `mode == FREE || mode == SONG`, never duplicated. DORMANT outside
   * Free/Song: nothing writes or reads free_clock/free_iteration unless
   * a_looper_mode is one of those two (verified by construction — see
   * finalize_master, mix_tracks_frame, advance_transport_frame,
   * viz_tap_frame's Free/Song-guarded call sites in engine_process.c). In
   * Multi/Sync/Band every track's length is a multiple of the ONE shared
   * e->clock (seg_base's `k` multiples), so this stays untouched at its
   * zero-initialized value for the engine's whole lifetime in those modes.
   * free_iteration mirrors e->loop_iteration (a free-running wrap count) for
   * the same reason e->loop_iteration exists: Band's sections
   * (B3b) instead reuse Sync's primary/multiple-division machinery, so this
   * field's only two consumers remain Free and Song. */
  le_loop_clock free_clock;
  uint64_t free_iteration;

  /* One Shot: a setting in every mode, untouched by clear/undo-to-empty.
   * Independent modes stop at their own wrap; shared modes use the track's
   * playback lap without changing the musical capture clock. */
  _Atomic int32_t a_one_shot;
  /* Musical quantization division override (accepted design, slice 2b): -1
   * inherits the global a_quantize_div, else a le_grid_div. Callback writes,
   * the audio thread reads it live (le_live_subdiv_ratio). Configure resets
   * it; clear does not (a setting, like a_one_shot). */
  _Atomic int32_t a_quantize_div_override;
  /* Overdub feedback override (slice 2b): the bits of a float; a negative
   * value inherits the global a_overdub_fb_bits. Same lifetime as the
   * division override above. */
  _Atomic uint32_t a_overdub_fb_bits;
  /* Audio-thread-local feedback actually applied at the write head: ramps
   * toward the effective coefficient one od_step per frame so a live change
   * never steps the retained layer (mix_tracks_frame). */
  float fb_cur;
  /* Frames of the take this track has read while sounding (PLAYING or
   * OVERDUBBING) on the shared clock, each output frame at the head's rate of
   * that frame, audio-thread-local (slice 2b, Once): counted by
   * le_shared_clock_one_shots and reset while the track is not sounding, so
   * a take finalized or launched mid-lap plays at least one full lap before
   * Once stops it at a lap end. */
  double sounding_frames;
  /* The audio-thread read head (engine_read_head.h): direction (Reverse,
   * #1162), origin in source frames and rate (Speed, #1179). The origin is
   * parked at 0 for the master path; a launch after an automatic Once end, a
   * Reverse turn and a rate step re-origin it so the index is continuous.
   * Direction is material, not runtime: it resets with the content
   * (le_transform_reset) and survives a retained reopen; the rate follows
   * the global Speed (e->speed). The turn window mixes prev_head, the
   * pre-turn head, over the first turn_frames frames (turn_left counts down
   * once per frame per track); both heads read the lane's live buffer, so
   * the window pins no other source. */
  le_read_head head;
  le_read_head prev_head;
  int32_t turn_left, turn_frames;
  /* Transpose (#1179 Part 3a). transpose_st is the stored pitch (-12..12),
   * transpose_eff what sounds (0 while the render is pending or bypassed).
   * src_ent[l] is the source render each lane reads this buffer (NULL: the
   * dry take); turn_ent[l] the source the turn window's old head reads, and
   * turn_power selects the equal-power law for a swap between sources
   * (equal-gain for a rate or direction turn over the same source). A render
   * the old head still reads is published in a_turn_src so the cache's
   * collector defers its free until the window ends (E4). */
  int32_t transpose_st, transpose_eff, turn_power;
  const le_wet_entry* src_ent[LE_MAX_LANES];
  const le_wet_entry* turn_ent[LE_MAX_LANES];
  le_wet_entry* _Atomic a_turn_src[LE_MAX_LANES];
  le_wet_entry* _Atomic a_src_pin[LE_MAX_LANES]; /* src_ent, published */
  _Atomic int32_t a_transpose_st, a_transpose_eff;
  /* Control's view of the stored pitch while TRANSPOSE commands are in
   * flight (le_effective_transposed), like Reverse's. */
  uint32_t transpose_posted;
  int32_t transpose_pending;
  _Atomic uint32_t a_transpose_applied;
  _Atomic int32_t a_reversed; /* published direction (snapshot) */
  _Atomic int32_t a_head_rate_milli; /* published head rate x1000 (#1179) */
  /* An integral-rate step that landed inside a window, to be put on a whole
   * sample once the window ends (le_head_land). Callback-only. */
  int32_t land_whole;
  /* Follow tempo (#1179 Part 4a): this track's override of the default
   * (-1 inherit, 0 keeps its recorded speed, 1 follows the song tempo),
   * callback-owned and published; and the span the perf log last named for
   * its head (0 = its own length), so a change is logged exactly once. */
  int32_t follow_override;
  _Atomic int32_t a_follow_override;
  /* Quantize (SEG-306): this track's own setting (le_loop_quant_pack; -1
   * inherits the default), callback-owned. */
  _Atomic int32_t a_loop_quantize;
  /* Whether the track wants other sound than its take as played, a pitch or
   * moved notes, so no print of the take plays (le_transpose_select, each
   * block). */
  int32_t take_altered;
  int32_t log_play_len;
  /* The shared-clock length the take was laid down against (0: the current
   * one), callback-owned and published for control's punch-in guard. A
   * retime fills it before moving the clock, so a following take reads at
   * speed * span_clock / clock length. */
  int32_t span_clock;
  _Atomic int32_t a_span_clock;
  /* The span a Session import gave this EMPTY track (#1179 Part 4b),
   * control-written by le_engine_import_span after the lane-0 import (which
   * clears it), adopted and cleared by the commit. Kept apart from
   * a_span_clock because the import's queued transform reset clears that. */
  _Atomic int32_t a_import_span;
  /* The anchor a Session import gave this EMPTY track (#854), the same way:
   * control-written by le_engine_import_anchor after the lane-0 import
   * (which clears it), adopted and cleared by the commit. */
  _Atomic int32_t a_import_anchor;
  /* Pitch across a retime (#1179 Part 4a-ii): this track's override of the
   * default (-1 inherit, 0 Unchanged: a stretch render keeps the pitch,
   * 1 Follows speed: the varispeed head moves it), callback-owned and
   * published; and the length of the source it sounds (0: its dry take),
   * published for the snapshot's pitch_effective_cents. */
  int32_t pitch_override;
  _Atomic int32_t a_pitch_override;
  _Atomic int32_t a_src_out;
  /* Control's view of direction while toggles are in flight
   * (le_effective_reversed): the number of REVERSE commands posted, the
   * direction they predict once applied, and the callback's count of REVERSE
   * commands processed (accepted or refused), released after a_reversed. */
  uint32_t reverse_posted;
  int32_t reverse_pending;
  _Atomic uint32_t a_reverse_applied;
  /* Automatic-end marker: an explicit launch starts at frame zero. It also
   * prevents a sibling's launch from automatically unparking this track. */
  int once_ended;
  /* Audio-thread-local (#1773). tail_spare_next: the lanes whose next mute
   * command, if it lands while the track is stopped and turns the lane from
   * unmuted to muted, leaves the gate open so the tail drains
   * (LE_CMD_SPARE_TAIL, which the Rec-mode Stop sends ahead of its stops and
   * mute). Any mute command of a lane spends its bit. gate_spared: some lane
   * of the track is muted with its gate open. Both clear when the track
   * runs again or is cleared. */
  uint32_t tail_spare_next;
  int gate_spared;
  /* Audio-thread-local (SEG-125): the muted lanes whose mute is the Rec-mode
   * Stop's own (LE_LANE_MUTE_STOP), which the live input through the track's
   * chain is still heard over. Any unmute, or another mute, ends it. */
  uint32_t stop_muted;
  /* Enabling Once during existing playback ends the current pass, even when
   * that pass began less than a full lap ago. */
  int once_current_pass;
  /* Audio-thread-local (#1228 Part 3b): how many take frames a Once take reads
   * behind its place on the clock, left there by external retimes that moved
   * the clock and not the take. Turning Once off gives them back
   * (le_once_rejoin). 0 for a take on its place, or relaunched at its own. */
  double once_lag;
  /* Audio-thread-local (#1782, le_engine_stop_record_park). LE_PARK_ARMED:
   * the overdub's armed grid end (pending_record, trigger 0) parks the
   * transport when it fires. Lane bits: the next mute of that lane is the
   * Rec-mode Stop's own, and waits for the park instead of punching the pass
   * out. Every new arm and every disarm clears it. In the struct's tail
   * padding, so le_track keeps its size. */
  uint32_t park;
} le_track;
/* Performance-recording capture state (le_perf_arm / le_perf_disarm,
 * segno_engine_api.h). Rings are allocated CONTROL-side at arm and freed
 * CONTROL-side only after the quiescent handshake in le_perf_disarm; the audio
 * thread only ever pushes into an already-published ring — the same
 * control-allocates/publish discipline as le_lane.fx.delay and the hosted-
 * plugin slot pointers. `armed` is the audio-thread-LOCAL mirror of the
 * published a_perf_armed atomic (like le_track.dub_slot mirrors
 * a_layer_in_flight): cheaper to test per frame than an atomic load, and the
 * only field of this struct the audio thread itself ever writes. */
typedef struct le_perf_capture {
  le_audio_ring master_ring;
  int32_t master_channels;  /* 1 (mono) or 2 (stereo) — the ring's frame width */
  int32_t master_out_ch[2]; /* captured output channel(s); [1] == -1 if mono */
  /* Follow output volume, frozen at arm (slice 3b): 0 taps the captured bus
   * after its chain and before its level, Mono, balance and mute (and before
   * the master gain and limiter); 1 also applies that bus level/mute. */
  int follow_output;
  float output_level;
  int output_muted;
  le_output_fx_snapshot output_fx;
  uint32_t output_enabled_mask;

  /* One stereo ring per hardware input, valid iff its bit is set in
   * input_mask (frozen at arm: inputs enabled later are not retroactively
   * captured). Each input's raw ring beside it is le_engine.perf_raw_ring. */
  le_audio_ring monitor_ring[LE_MAX_MONITORED_INPUTS];
  uint64_t input_mask; /* bit s: source s, instruments included (#1197) */

  int armed;
  /* The capture frame the audio thread is processing, for the first-drop
   * record (#1198). Audio-thread-local, set once per frame while armed. */
  uint64_t tap_frame;

  /* The sample-accurate event log (part 3): every audibility-affecting
   * command the audio thread applies, plus a handful of transport facts
   * (record start/end, loop length locked, layer retired), tagged with the
   * capture frame it occurred at and pushed here for perf_drain.c to append
   * to events.log. Audio-thread-producer, so it lives alongside the taps
   * above rather than being control-allocated at arm like the audio rings —
   * a fixed-size field the same way evt_ring is (see le_engine below), just
   * re-initialised (head/tail reset) on every arm so a session never sees a
   * stale entry from a previous one. See docs/formats/performance-event-log-
   * format.md for the audited command table and on-disk format. */
  le_perf_log_ring log_ring;
  le_perf_log_entry log_storage[LE_PERF_LOG_RING_CAPACITY];
  /* The lanes, one bit each, whose chain a recipe has logged since the arm:
   * the first one logs every setting, since the chain the callback ran at the
   * arm may already differ from the arm snapshot's. Audio thread only. */
  uint8_t lane_fx_logged[LE_MAX_TRACKS];
  _Static_assert(LE_MAX_LANES <= 8, "lane_fx_logged holds a bit a lane");
  uint32_t track_fx_logged; /* the same for the Track stage, a bit a track */
  uint64_t input_fx_logged; /* and for the inputs, a bit an input */

  /* How each captured input is heard, as the log says so far
   * (LE_PLOG_INPUT_HEARD): the gain on the last frame, and a bit an input for
   * where it goes and for the chains that run. Audio thread only. */
  float input_gain[LE_MAX_MONITORED_INPUTS];
  uint64_t input_open, input_runs;
  float gate_step; /* le_gate_step_size at the take's rate */

  /* A second, control-thread-producer instance for the direct-atomic setters
   * that bypass the command ring entirely (FX/monitor params, the limiter,
   * overdub feedback, and the common in-track undo/redo swap) — splitting by
   * producer thread keeps both rings single-producer/single-consumer with no
   * new synchronization, at the cost of the drain thread appending two
   * streams to events.log that are monotonic per-stream but not globally
   * merged (see the format doc). Sized far smaller than log_ring: these are
   * human-paced UI edits, not per-buffer audio-thread traffic. */
  le_perf_log_ring log_ctrl_ring;
  le_perf_log_entry log_ctrl_storage[LE_PERF_LOG_CTRL_RING_CAPACITY];

  /* Retired-layer persistence (part 5, D-LAYER): every completed overdub
   * pass's PCM, copied into a fresh heap buffer the moment it retires —
   * before pool eviction, a track clear, or redo-invalidation can reclaim
   * its slot and let a later write destroy it. Control-thread-producer
   * (le_stage_layer, engine_commands.c), drained by perf_drain.c
   * into numbered layer files + sidecar manifest entries. Re-initialised on
   * every arm, same as the two rings above. */
  uint32_t next_image_id; /* sole control producer, reset after joined capture */
  /* Per-slot image identity (#1143): the control thread stages an immutable
   * copy of a history slot BEFORE publishing it live and records the staged
   * id here (0 = no image: staging refused, or the slot was written by a path
   * without one). The callback reads the live slot's entry at the frame it
   * first mixes that slot and logs it, so the fact names exactly the PCM that
   * became audible. The callback zeroes the live slot's entry when an overdub
   * starts to write it (SEG-50). Relaxed stores paired with the release publish of a_live
   * (le_track_publish_live) and the callback's acquire load of lane 0's
   * a_live. Zeroed with the struct at configure and explicitly at every arm. */
  _Atomic uint32_t slot_image[LE_MAX_TRACKS][LE_POOL_SLOTS];
  /* The live slot and content revision each track had when the bundle last
   * got its image: written with the arm snapshot, or staged before it was
   * replaced (SEG-50, le_stage_played_image). exported_*: what
   * le_perf_note_loop last said the bundle has, which is how the arm and the
   * disarm know what their snapshot holds. Control thread only. */
  int32_t played_slot[LE_MAX_TRACKS];
  uint32_t played_rev[LE_MAX_TRACKS];
  int32_t exported_slot[LE_MAX_TRACKS];
  uint32_t exported_rev[LE_MAX_TRACKS];
  /* How many takes and passes the log says each track finished in this
   * capture: a played image carries the count it was copied at, which tells
   * the renderer what it is the result of. Written by the callback. */
  _Atomic uint32_t a_results[LE_MAX_TRACKS];
  le_layer_staging_ring layer_staging_ring;
  le_staged_layer* layer_staging_storage[LE_LAYER_STAGING_RING_CAPACITY];
  /* Every image that is not written yet (engine_image.h). Control thread. */
  le_staged_layer* images;
  /* One of them for each track: what it played as an overdub was posted, and
   * that image's revision. Its undo layer is the file of that loop, so this one
   * is written only if the track is replaced before the layer comes back
   * (le_keep_played). */
  le_staged_layer* kept[LE_MAX_TRACKS];
  uint32_t kept_rev[LE_MAX_TRACKS];
  /* One more for each track that a Clear or the performance's Stop is on its way
   * to while an overdub may write it: what it plays by then is known once the
   * callback has applied the command, number [cut_command] (le_cut_collect). */
  le_staged_layer* cut[LE_MAX_TRACKS];
  uint32_t cut_command[LE_MAX_TRACKS];
  /* One more than the results after which the bundle has what the track plays,
   * 0 for none. */
  uint32_t played_results[LE_MAX_TRACKS];
  /* The Stop that waits for the callback, by number, 0 for none. Who sets it to
   * 0 decides (le_perf_disarm): the callback, which ends the take then, or
   * control, which waited too long and takes it back. */
  _Atomic int32_t a_stop;
  int32_t stops; /* numbers given */

  /* The capture-to-disk drain thread (perf_drain.h), spawned by le_perf_arm
   * right after the ring set above is published and joined by le_perf_finish
   * before the rings are freed. Opaque here (perf_drain.c owns the
   * definition) — control-thread lifecycle only; engine_process.c never
   * touches it. NULL when not armed. */
  struct le_perf_drain* drain;
  /* 1 from the disarm until the take's last files are written
   * (le_perf_finish). Control thread. */
  int saving;
} le_perf_capture;

/* ---- Tuner analysis geometry (independent of the octaver's constants) ----
 *
 * Decimate by 8: at a 48 kHz device that is a 6 kHz analysis rate, where the
 * LE_TUNER_MIN_HZ floor is 200 lags rather than the 1600 it would be at the
 * device rate. LE_TUNER_WIN must hold at least 2x the longest lag (the
 * detector clamps maxlag to n/2) with room left for integration.
 *
 * The floor is 30 Hz because bass low B is 30.87; the ceiling is the
 * octaver's, which is already well above any instrument fundamental a tuner
 * meets. Detect every LE_TUNER_HOP decimated samples — ~43 ms at 6 kHz, far
 * finer than a needle needs to look continuous. */
#define LE_TUNER_DECIM 8
#define LE_TUNER_WIN 768
#define LE_TUNER_HOP 256
#define LE_TUNER_MIN_HZ 30
#define LE_TUNER_MAX_HZ 1000

/* Full-rate refinement ring. The decimated estimate is accurate to a fraction
 * of a DECIMATED sample, which is sub-cent down at low B (a 200-sample period)
 * but several cents up at the top of a guitar's range (an 18-sample period) —
 * decimation buys cost at the price of resolution, and a tuner that is six
 * cents out is a tuner nobody trusts. A narrow search at the DEVICE rate
 * around the coarse lag buys the resolution back for a fraction of the coarse
 * pass, because it only ever walks ~2x LE_TUNER_DECIM lags.
 *
 * 2048 frames is ~43 ms at 48 kHz: several periods of anything above ~100 Hz,
 * which is exactly the range where refinement is needed. Below that the
 * coarse estimate is already sub-cent and the refinement declines to run. */
#define LE_TUNER_RAW 2048

/* Fixed readback copied under the timing sequence. Only a full control-thread
 * snapshot refreshes the cache; standalone track reads are side-effect free. */
typedef struct le_record_timing_readback {
  int32_t default_timing, remembered_division;
  int32_t track_timing[LE_MAX_TRACKS];
  uint32_t revision;
  int32_t result;
} le_record_timing_readback;

/* LE_CMD_RENDER_FREEZE (#1202): the read law of every selected source at
 * the drain that applies the command, written by the audio thread into this
 * control-allocated record and published by a_done (release). base0 is the
 * source's clock position at the top of the iteration the freeze lands in;
 * render frame f reads le_head_index({reversed, offset, 1}, base0 + f, span):
 * the live head's law with Speed removed (plan 4.6). */
/* What LE_CMD_BOUNCE / LE_CMD_BOUNCE_RECOVER install (#1202, Part 4a): one
 * control-allocated bundle per request, retained until its callback outcome
 * is collected (le_engine_drain_events). The callback installs `target` on
 * `channel` in one drain — topology (lane count, routing, mix), chains, image,
 * length, clock, state, mutes, Fade, direction — and first records the track
 * as it was into `prev`, which control files as the history entry. */
enum { LE_BOUNCE_APPLY = 0, LE_BOUNCE_UNDO = 1, LE_BOUNCE_REDO = 2 };

/* The longest a Bounce waits for a replaced chain's tail to drain, and the
 * output level below which the tail counts as gone (-80 dBFS). */
#define LE_BOUNCE_TAIL_MAX_SECONDS 8
#define LE_BOUNCE_TAIL_QUIET 1.0e-4f

/* What a finished render's length is measured against (SEG-212): the span a
 * source that follows the tempo played over in it. That source's span now
 * tells how far the tempo has moved since (le_render_ref_lap). span 0: no
 * source follows the tempo. `lap` is the answer a Bounce was admitted with, 0
 * when that was the clock: it stands once the source has changed. */
typedef struct le_render_ref {
  int32_t channel;
  int32_t span;
  uint32_t audio_rev;
  int32_t lap;
} le_render_ref;

/* What an import was admitted as (SEG-225). */
typedef struct le_import_plan {
  int32_t defines; /* it defines the shared loop */
  int32_t loop;    /* else the loop it joins, in frames; 0 in Free and Song */
  int32_t bars;    /* > 0: it is this many bars, which sets the tempo */
} le_import_plan;

typedef struct le_bounce_bundle {
  int32_t channel;
  int32_t op;         /* LE_BOUNCE_APPLY / _UNDO / _REDO */
  le_hist_entry target; /* slot -1 with state EMPTY = install an empty track */
  int32_t reclock_to; /* > 0: the master becomes this length (keeps running),
                       * at the tempo `target` was made at (le_bounce_master) */
  le_render_ref render; /* APPLY: the tempo the render was made at */
  le_import_plan plan; /* APPLY of an import (SEG-225), else zero */
  int32_t has_mix;
  le_mix_settings mix; /* the destination's topology and mix */
  struct le_prepared_fx* lane_fx;
  struct le_prepared_fx* track_fx;
  le_hist_entry prev; /* callback-written: the track before the install */
  /* The sources this motion clears (APPLY, REDO) or brings back (UNDO), with
   * their CLEAR entries: callback-written when it clears them, control-written
   * when it brings them back. target.members names them. */
  le_hist_entry member[LE_MAX_TRACKS];
  /* Control-written at post: the live slot the install replaces, which the
   * collect files as history. track_select_slot never hands it, or
   * target.slot, out while the bundle is in flight. */
  int32_t out_slot;
  int32_t receipt; /* control-written at post: the index in e->receipts */
  /* Callback-written when the install waited for a tail: the state the
   * track had before the Bounce stopped it, which Undo restores. */
  int32_t parked;
  int32_t parked_state;
  int32_t parked_beside; /* another track was playing when the wait began */
  _Atomic int32_t a_withdrawn; /* control: end it, changing nothing */
  _Atomic int32_t a_result; /* 1 while pending, then LE_OK / LE_ERR_NOT_READY */
} le_bounce_bundle;

/* Whether [b] is posted and the callback has neither installed nor refused it
 * (control thread). a_commands_published cannot answer this: it passes the
 * Bounce's command in the block that dequeues it, while the install may wait
 * there for a tail (le_track.bounce_parked). */
static inline int le_bounce_pending(le_bounce_bundle* b) {
  return b != NULL &&
         atomic_load_explicit(&b->a_result, memory_order_acquire) == 1;
}

/* `len` is the take's recorded length and `span` the song frames it plays over
 * (le_track_play_span): base0 and offset count in the span, so a take that
 * follows the tempo reads as it sounds. */
typedef struct le_render_freeze_src {
  int64_t base0;
  int32_t reversed, offset, len, span, slot, state;
  float fade;
  uint32_t audio_rev;
} le_render_freeze_src;

typedef struct le_render_freeze {
  uint64_t i_ref;
  le_render_freeze_src src[LE_MAX_TRACKS];
  /* The job this record belongs to: control stores a_id before posting; the
   * callback fills the record only for a matching id and then publishes
   * a_done = id. A stale command for an older job therefore never touches a
   * newer job's record, and the record (engine-owned) outlives every job. */
  _Atomic uint32_t a_id;
  _Atomic uint32_t a_done;
} le_render_freeze;

/* Work the sliced tuner analysis is allowed to do per DEVICE frame, in
 * difference-function inner iterations. A whole pass (coarse + refinement) is
 * at most ~184k iterations and fires once per LE_TUNER_HOP * LE_TUNER_DECIM =
 * 2048 device frames, i.e. ~90 iterations per frame; budgeting 192 leaves
 * roughly 2x headroom, which is what makes a pass finish inside its own hop at
 * BOTH ends of the block-size range — at 32 frames a hop is 64 blocks, at 1024
 * frames it is two. Below that headroom the large-block end would silently
 * halve the tuner's refresh rate.
 *
 * Budgeting per FRAME rather than per block is the point: the per-block slice
 * scales with the block exactly as the DSP around it does, so the tuner costs
 * the same per frame at every period instead of dumping a whole pass into one
 * callback. Worst case for one block is this budget plus one integration
 * length of overshoot (a lag is never split), and in the refinement up to
 * LE_YIN_GROUP - 1 lags worked out ahead of their charge (le_refine_step,
 * each a fraction of a lag alone's cost, #1755). See tuner_slice. */
#define LE_TUNER_WORK_PER_FRAME 192


/* Where a sliced tuner detection has got to. IDLE also means "no pass in
 * flight", which is what a hop boundary tests before starting one. */
typedef enum le_tuner_phase {
  LE_TUNER_PHASE_IDLE = 0,
  LE_TUNER_PHASE_COARSE, /* the decimated YIN pass */
  LE_TUNER_PHASE_REFINE, /* the narrow device-rate difference function */
} le_tuner_phase;

/* One in-flight tuner detection, sliced across callbacks.
 *
 * Both analysis windows are FROZEN copies taken at the hop boundary that
 * started the pass: the live ring and the live decimated window keep advancing
 * underneath while the pass runs, and a difference function computed over a
 * moving window is not a difference function. `sr` is frozen for the same
 * reason — the published Hz must be divided by the rate the samples were
 * captured at, not by whatever the device is running at when the pass ends. */
typedef struct le_tuner_pass {
  int32_t phase;           /* le_tuner_phase */
  int32_t sr;              /* device rate this pass was started at */
  float win[LE_TUNER_WIN]; /* frozen decimated window */
  float raw[LE_TUNER_RAW]; /* frozen device-rate window, oldest sample first */
  int32_t raw_valid;       /* 0 until the device-rate ring has filled once */
  le_yin_pass yin;
  float dp[LE_TUNER_WIN / 2 + 1]; /* the tuner's maxlag is clamped to n/2 */
  float conf;   /* coarse voicing confidence, published with the refined Hz */
  float coarse; /* coarse period, rescaled to DEVICE-rate samples */
  le_lag_refine ref; /* the device-rate refinement (le_refine_*) */
} le_tuner_pass;

/* One backing read head (#1200): see le_engine.backing_cur. */
typedef struct le_backing_voice {
  struct le_backing_buffer* buf;
  int32_t pos;      /* next frame to read */
  int32_t ramp_n;   /* frames of the current ramp already played */
  int32_t ramp_len; /* 0 = no ramp (steady unity on the loaded voice) */
  float ramp_from;  /* the fade voice's starting gain */
  int owns;         /* fade voice only: frees its buffer when it ends */
} le_backing_voice;

/* The engine-owned backing buffer: interleaved stereo float32. */
struct le_backing_buffer {
  float* pcm;
  int32_t frames;
  int32_t sample_rate;
};

/* ---- Instruments (#1197) ----
 * One note event on a control-to-audio instrument ring. `seq` is the
 * control thread's posting order across both rings, so the callback applies
 * note-ons and releases in the order they were sent. */
typedef struct le_inst_event {
  uint32_t seq;
  uint32_t origin;
  uint8_t kind; /* LE_INST_NOTE_ON / _NOTE_OFF / _SET_PATCH (engine_instruments.c) */
  uint8_t slot;
  uint8_t note;
  uint8_t velocity;
} le_inst_event;

/* A single-producer single-consumer ring of le_inst_event over caller
 * storage (capacity a power of two; one slot is kept empty). */
typedef struct le_inst_ring {
  _Atomic uint32_t head; /* consumer */
  _Atomic uint32_t tail; /* producer */
  uint32_t mask;
  le_inst_event* slots;
} le_inst_ring;

struct le_synth; /* synth_voice.h, owned by the audio thread after configure */

/* One lane's spare buffers (le_engine.spares, #900). */
typedef struct le_lane_spares {
  float* standby;
  int32_t standby_cap;
  _Atomic int32_t a_standby_ready;
  float* zero_spare;
  int32_t zero_spare_cap;
} le_lane_spares;

/* ---- The heard image (#1713, engine_heard.c) ----
 *
 * What the player heard while a take was recorded: the output of the input
 * chain the lane records, captured in stereo beside the clean mono take.
 * The take plays it back, so a take never depends on a live copy of the
 * chain (and so never on the effects budget), and the clean take stays for
 * an edit to re-run the effects from (the lane's source, below).
 *
 * The image is two more planes (left, right) per pool slot, in lockstep
 * with the clean slot: plane[p][s] belongs to le_lane.pool[s], holds exactly
 * le_lane.pool_cap[s] frames, and is allocated, resized, retired and freed
 * with it, by the same thread under the same rules. So whatever may read
 * pool[s] may read plane[p][s], and everything that only moves slots (Undo,
 * Redo, Peel, Clear and its restore) carries the image with no code of its
 * own. A slot holds both planes or neither; one with neither plays clean.
 *
 * The audio thread writes the planes while the track captures, after the
 * block's monitor jobs (the chain's output exists only then): the first
 * frame loop logs where it wrote the clean take (le_heard_log) and the
 * post-pass (le_heard_post) writes the chain's output there. */
#define LE_HEARD_PLANES 2

/* A lane's source (le_engine_set_lane_source): its heard image when the
 * live slot holds one, or its clean take through its chain. */
#define LE_HEARD_SOURCE_HEARD 0
#define LE_HEARD_SOURCE_CLEAN 1

typedef struct le_heard {
  /* The planes, by plane and pool slot; NULL for a slot with no image.
   * Atomic (relaxed, through le_heard_plane / le_heard_plane_set) because
   * the attach below is installed by the callback while the control thread
   * may read the same entry; every other entry has one writer at a time
   * under the clean slot's rules, and relaxed costs nothing over a plain
   * pointer. */
  float* _Atomic plane[LE_HEARD_PLANES][LE_POOL_SLOTS];
  /* Control: each slot's plane size, which is its clean slot's pool_cap
   * whenever the callback may read the slot. */
  int32_t cap[LE_POOL_SLOTS];
  /* Slots holding planes, written by whichever thread installs or drops
   * them (relaxed): the callback reads the planes of a lane only while this
   * is nonzero, which keeps a lane that never held an image off every heard
   * path. */
  _Atomic int32_t a_slots;
  /* LE_HEARD_SOURCE_*, a direct store (le_engine_set_lane_source). */
  _Atomic int32_t a_source;
  /* Callback: the source crossfade, 1 playing the image, 0 the clean take
   * through the chain. */
  float mix;
  /* Control-owned spares, the clean slot's twins (le_lane_spares). */
  float* standby[LE_HEARD_PLANES];
  int32_t standby_cap;
  _Atomic int32_t a_standby_ready[LE_HEARD_PLANES];
  float* zero_spare[LE_HEARD_PLANES];
  int32_t zero_spare_cap;
  /* le_engine_heard_attach: planes copied from the live clean slot, posted
   * with LE_CMD_HEARD_ATTACH. The callback installs them if [attach_slot]
   * is still live and holds no image (it is the only writer of that slot's
   * entries then), and reports through a_attach_done (release) and
   * a_attach_ok. Control owns attach[] until the report and frees it on a
   * refusal. [attach_slot] is -1 while none is in flight. */
  float* attach[LE_HEARD_PLANES];
  int32_t attach_slot;
  uint32_t attach_posted;
  _Atomic uint32_t a_attach_done;
  _Atomic int32_t a_attach_ok;
  /* Callback, as the block started (le_heard_block_begin), so each change
   * lands on a block edge the performance log can name: whether the lane's
   * source is HEARD, and whether its source renders can play the image at
   * the track's pitch (a render made before the image was cannot, and the
   * lane plays its clean take there). src_logged: the LE_PLOG_HEARD_SOURCE
   * value last logged, -1 for none since the arm. */
  int32_t src_blk;
  int32_t img_blk;
  int32_t src_logged;
  /* Callback: what the pass being captured records of the input chain, as
   * its last write left it: 1 the Pre run (the lane has Post entries, #1741),
   * 0 the whole chain, between while it fades from one to the other
   * (SEG-198); and the one it goes to. */
  float pre_mix;
  float pre_to;
  /* Control: the session import on this lane (le_engine_import_begin). The
   * ordinal staged last (-1: none), the only one that takes audio and a heard
   * image; the frames its clean and its heard image still wait for; and, a bit
   * each, the ordinals that have all of theirs since the lane began at 0. */
  int32_t import_ordinal;
  int32_t import_left[2];
  uint32_t import_whole[LE_POOL_SLOTS / 32];
} le_heard;

/* One record of a track's heard log, in the order the first frame loop made
 * it: a frame's writes (LE_HEARD_REC_WRITE: the RECORDING write `a`, the
 * overdub write `b` at gain `g` over feedback `fb`, the #728 seam overlap
 * write `c`, all in live slot `slot`, -1 for none), or one of the content
 * operations the first loop makes mid-block, replayed on the planes at the
 * same point (le_heard_op). */
enum {
  LE_HEARD_REC_WRITE = 0,
  LE_HEARD_REC_SEAM_FOLD,   /* le_seam_fold: slot, len a, F b */
  LE_HEARD_REC_SHADOW_FOLD, /* le_seam_fold_dub_shadow: shadow slot2, live
                             * slot, len a, F b */
  LE_HEARD_REC_FADE_OUT,    /* le_lanes_fade_out_to: slot, last a, len b,
                             * frames c */
  LE_HEARD_REC_FADE_IN,     /* the #730 taper's start: slot, start a, len b,
                             * frames c */
  LE_HEARD_REC_COPY,        /* le_dub_copy: slot -> slot2, from a on, b
                             * frames, len c */
  LE_HEARD_REC_FOLD,        /* the Sync fold's run (le_fold_step): slot,
                             * shadow slot2, from b on, frames c */
};

typedef struct le_heard_rec {
  uint32_t i;   /* the callback frame (le_engine.heard_i) */
  uint8_t kind; /* LE_HEARD_REC_* */
  uint8_t first; /* a write: the first of a fresh take */
  int16_t slot, slot2;
  int32_t a, b, c;
  float g, fb;
} le_heard_rec;

/* A block's records for one track: one write record per frame at most,
 * plus the handful of operations a capture's start and end make. Records
 * past the end are dropped and counted (le_heard_log.dropped): the planes
 * then miss those writes, which only a block with dozens of finalizes could
 * reach. */
#define LE_HEARD_LOG_CAP (LE_FX_BLOCK + 64)

static inline float* le_heard_plane(const le_heard* h, int p, int32_t slot) {
  return atomic_load_explicit(&((le_heard*)h)->plane[p][slot],
                              memory_order_relaxed);
}
static inline void le_heard_plane_set(le_heard* h, int p, int32_t slot,
                                      float* b) {
  atomic_store_explicit(&h->plane[p][slot], b, memory_order_relaxed);
}
typedef struct le_heard_log {
  int32_t n;
  uint32_t dropped;
  le_heard_rec rec[LE_HEARD_LOG_CAP];
} le_heard_log;

/* The heard image's rendered tails (#1713 part 3, engine_heard_tail.c).
 * When a capture pass on a lane holding an image ends (a take closing into
 * play, a punch-out), the input chain keeps ringing: the player hears that
 * ring-out live on the first repeat, and from the second repeat on it belongs
 * in the image, as a chain on the lane would have wrapped it. The cache
 * worker renders the chain's tail from the last LE_HEARD_TAIL_WINDOW_S
 * seconds of its input (a fresh state warmed by that input, then silence
 * until the tail falls below -80 dBFS or LE_HEARD_TAIL_MAX_S passes), and
 * the callback adds it into the image after the pass's last written
 * position, one frame per frame of time since the end, wrapping at the
 * loop: always behind the read head, so the live ring-out is never heard
 * twice. A new capture on the track, Stop, a length or slot change, Reverse
 * or Speed drop what is not added yet. */
#define LE_HEARD_TAIL_WINDOW_S 12
#define LE_HEARD_TAIL_RING_S 16
#define LE_HEARD_TAIL_MAX_S 20

/* One input's recent chain input, raw (before the capture trim), indexed by
 * FX clock modulo [cap], a power of two (so the 32-bit clock's wrap keeps
 * the index continuous): written by the callback for every input a
 * capturing heard lane records (le_engine.heard_inputs), read by control
 * when a pass ends. The buffer is mapped and freed by control; [a_end] is
 * the clock after the last frame written, [a_begin] the clock where the
 * current run of frames started (earlier clocks hold an older run). */
typedef struct le_heard_ring {
  float* _Atomic buf;
  /* An instrument source's right channel (SEG-109 P1), at the same indices
   * as [buf] (its left), mapped with it; NULL for a device input, whose
   * window feeds the chain on both sides. */
  float* _Atomic buf_r;
  int32_t cap;
  _Atomic int32_t a_started;
  _Atomic uint32_t a_begin;
  _Atomic uint32_t a_end;
  /* The run before the current one, [a_prev_begin, a_prev_end): its frames
   * stay readable until the current run writes over them, for a pass on
   * another track that ended in it. */
  _Atomic uint32_t a_prev_begin;
  _Atomic uint32_t a_prev_end;
} le_heard_ring;

/* A track's capture pass as the callback sees it (callback only): whether
 * it is writing, whether a fresh take began whose first write is still to be
 * logged, the clock and loop position of its last write, and how many passes
 * have ended. */
typedef struct le_heard_pass {
  int32_t capturing;
  int32_t fresh;
  uint32_t last_clock;
  int32_t last_pos;
  uint32_t gen;
} le_heard_pass;

/* What a pass's end leaves for its tail, written by the callback and read
 * by control after the LE_EVT_HEARD_TAIL naming [a_gen]: a sequence lock,
 * [a_gen] 0 while the callback writes, so a later end overwriting it while
 * control reads is seen and that end's tail skipped. */
typedef struct le_heard_end {
  _Atomic uint32_t a_gen;
  int32_t slot;
  uint32_t last_clock;
  int32_t last_pos;
  int32_t len;
  uint32_t lanes;
  int32_t input[LE_MAX_LANES];
  float trim[LE_MAX_LANES];
  float pre_mix[LE_MAX_LANES]; /* le_heard.pre_mix and pre_to */
  float pre_to[LE_MAX_LANES];
  le_fx_tempo tempo[LE_MAX_LANES];
} le_heard_end;

struct le_heard_tail; /* engine_heard_tail.c */


/* Chain owners whose parameters live in le_engine.fx_param_store: every lane,
 * every track bus, every monitor, every output bus and the All tracks config. */
#define LE_FX_PARAM_OWNERS                                          \
  (LE_MAX_TRACKS * LE_MAX_LANES + LE_MAX_TRACKS + LE_MAX_MONITORED_INPUTS + \
   LE_MAX_OUTPUT_BUSES + 1)

/* The pitch bridge (#1675, engine_bridge.h) of one track. `on` is 1 while the
 * track wants a stretch render it does not hold yet (Follow tempo, Pitch
 * Unchanged, off its span): its dry take, or its plain Transpose render,
 * plays through each lane's grains at its own pitch instead of through the
 * varispeed. `turn` says the old head of a turn window still mixing was
 * bridged, so it keeps its pitch through the window too. Callback-owned;
 * set by le_transpose_select and le_turn_begin. */
typedef struct le_track_bridge {
  int32_t on, turn;
  le_bridge lane[LE_MAX_LANES];
} le_track_bridge;

/* One MIDI output of the scheduler (#1228 Part 6), under le_clock_send.lock. */
typedef struct le_clock_send_slot {
  le_midi_out_port* out; /* NULL when nothing is attached */
  le_clock_out_config config; /* kept while nothing is attached */
  int32_t thru;               /* repeats its own device's input; kept too */
  int32_t thru_port;          /* the input port it last repeated, and... */
  uint16_t thru_notes;        /* ...the channels of the notes and controls */
  le_clock_out place;
  int32_t relay_started; /* 1 + the source port whose Start or Continue was
                          * passed on, 0 after its Stop */
} le_clock_send_slot;

/* Clock send (#1228 Part 6, engine_clock_send.c): what the audio thread
 * publishes, and the scheduler thread that is the only writer of every
 * attached output. */
typedef struct le_clock_send {
  /* 1 while an attached output has Clock on. The audio thread and the MIDI
   * input threads do nothing for this feature while it is 0. */
  _Atomic int32_t a_on;

  /* Audio thread: the clock as of the last block. */
  int32_t armed;     /* a_on, as this block found it */
  int32_t active;
  uint64_t frame;    /* the block's first frame (frame_clock)... */
  double block_ns;   /* ...and its filtered time */
  le_clock_time time;
  uint32_t epoch;
  int64_t first_tick;
  double ticks;      /* at the end of the last block */
  double tick_frames;
  double lap;        /* ticks in the loop, 0 with no grid */
  double origin;     /* the count is the loop's phase + origin + whole laps */
  int64_t pos;       /* the loop's position, frames */

  /* The published anchor: a seqlock over relaxed atomics (doubles as bits).
   * Written by the audio thread, or by configure while none runs. */
  _Atomic uint32_t a_seq;
  _Atomic uint32_t a_active;
  _Atomic uint32_t a_epoch;
  _Atomic int32_t a_ticks_per_bar;
  _Atomic int64_t a_first_tick;
  _Atomic uint64_t a_ticks_bits;
  _Atomic uint64_t a_t_ns_bits;
  _Atomic uint64_t a_ns_per_tick_bits;

  /* The scheduler sleeps on this word; whoever has news for it bumps it. */
  _Atomic uint32_t a_wake;
  _Atomic int32_t a_quit;
  _Atomic uint32_t a_late_ticks;
  int32_t running; /* the thread exists; control thread */
  int32_t rt;      /* it runs at SCHED_FIFO; set before it starts */
  pthread_t thread;

  /* Between the scheduler and the control thread; never the audio thread. */
  pthread_mutex_t lock;
  le_clock_send_slot slots[LE_MAX_MIDI_OUTS];
  char input_device[LE_MAX_MIDI_PORTS][LE_MIDI_DEVICE_CHARS];
  uint32_t thru_begun; /* the last number given to a port's a_thru */
} le_clock_send;

/* What waits (SEG-201, engine_track_wait.inc). GRID: a stop that waits for a
 * capture's armed end, and then does `when`. */
enum {
  LE_WAIT_NONE = 0,
  LE_WAIT_START,
  LE_WAIT_END,
  LE_WAIT_FADE,
  LE_WAIT_GRID,
};
typedef struct le_wait {
  int32_t kind;
  int32_t when; /* GRID: a le_stop_when, and its fade-out's time */
  float seconds;
  int64_t elapsed, total; /* frames waited; FADE: the whole fade-out */
} le_wait;
typedef struct le_track_wait {
  le_wait w;
  int32_t alone;    /* stopped while others ran: le_unpark_stopped skips it */
  int32_t from_top; /* its next start is from its own beginning */
  /* A stop's fade-out drives le_track::fade; the track's own Fade is kept
   * here until the track is silent. `fading` while a stop waits on it. */
  int32_t fade_kept, fading;
  le_fade keep;
  /* Published: frames left << 32 | progress (24 bits) << 8 |
   * le_track_transport_wait. */
  _Atomic uint64_t a_wait;
} le_track_wait;
/* The stop of the whole rig. */
typedef struct le_stop_all {
  le_wait w;
  int32_t lead;    /* the track it was asked on */
  int32_t follow;  /* END: the track whose pass it plays out */
  uint32_t spared; /* the tracks a press called it off for */
} le_stop_all;

/* What the take on a track, or the one that waits to start, asks of the memory
 * (engine_take.h). Control thread. */
typedef struct le_take_claim {
  uint64_t ticket;   /* the command that starts it, 0: there was no take yet */
  uint64_t tried_at; /* a_frames when its limit last stayed behind, 0: not */
  int32_t buffers;   /* that it writes: one a lane, three with effects */
  int over_loop;     /* another loop gives its length */
  int wraps;         /* it goes on at the loop's top, into its start */
  int dub;           /* it may go on as an overdub */
} le_take_claim;

struct le_engine {
  /* The device backend driving the lifecycle (le_select_backend's choice),
   * remembered so le_engine_stop / le_engine_destroy release the device through
   * the same seam that opened it. NULL until the first device open; set once the
   * device is open (so "running implies backend set") and retained across
   * stop/start cycles. close() is idempotent, so a stale value never harms. */
  const le_device_backend* backend;

  ma_device device;
  int device_initialised;

  /* Snapshot, published as independent atomics. */
  _Atomic int32_t a_running;
  /* 1 while the device is present, 0 once a device-lost/rerouted/stopped
   * notification fires. Written only by the RT-adjacent notification callback
   * (store-only, no work) and the lifecycle calls; read into the snapshot.
   * The callback stores `relaxed` (it carries no other state and must not block
   * the audio thread); the lifecycle store and the snapshot load use
   * release/acquire to match the `a_running` publication they sit beside. The
   * flag is a single independent value, so plain visibility is all that's
   * required either way. */
  _Atomic int32_t a_device_present;
  _Atomic int32_t a_configured;
  _Atomic int32_t a_sample_rate;
  _Atomic int32_t a_buffer_frames;
  _Atomic int32_t a_in_channels;    /* negotiated hardware capture channels */
  _Atomic int32_t a_out_channels;   /* negotiated hardware playback channels */
  /* Input channels whose Core Audio label marks them as loopback; never
   * recorded, monitored, or routable. Computed once at device open. */
  _Atomic uint32_t a_excluded_input_mask;
  /* Structural output gate: bit c set => output channel c is ENABLED (a routing
   * target). A cleared bit removes the output from the mix fan-out while leaving
   * every lane/monitor mask untouched. Written by the control thread
   * (LE_CMD_SET_OUTPUT_ENABLED), read once per process() on the audio thread and
   * published in the snapshot. All bits set on a fresh configure (default-on). */
  _Atomic uint32_t a_output_enabled_mask;
  _Atomic uint64_t a_frames;
  /* EVERY backend dropout this session, classifiable or not -- published as
   * le_snapshot.xrun_count. Fed by le_engine_note_backend_xrun, which bumps
   * this BEFORE the kind is range-checked, so a dropout reported with a kind
   * outside le_xrun_kind moves this counter while landing in no per-kind
   * bucket. cb_timing below carries the same events broken out per kind and
   * per window, and those buckets sum to this only for kinds THIS BUILD KNOWS
   * -- which is every kind any shipping backend produces today (ALSA passes
   * 0/1/2). */
  _Atomic uint32_t a_xruns;
  /* Audio-callback telemetry (#722): per-callback duration vs the period
   * deadline, the entry-to-entry gap detector, and the per-kind dropout
   * tallies -- each in a session window and an armed window. Written from the
   * device callback (relaxed atomics, no allocation/lock/syscall beyond the
   * clock read); read by le_engine_get_snapshot. See engine_telemetry.h. */
  le_cb_timing cb_timing;
  _Atomic uint32_t a_in_rms_bits;
  _Atomic uint32_t a_in_peak_bits;
  /* Per-channel block peaks and the capture trim (accepted design, slice
   * 3): see le_snapshot's input_peaks / output_peaks / input_trim. */
  _Atomic uint32_t a_in_peak_ch_bits[LE_MAX_CHANNELS];
  _Atomic uint32_t a_out_peak_ch_bits[LE_MAX_CHANNELS];
  _Atomic uint32_t a_in_trim_bits[LE_MAX_CHANNELS];
  _Atomic uint32_t a_out_rms_bits;
  _Atomic uint32_t a_out_peak_bits; /* master-bus block peak, post gain+limiter */


  /* ---- Tuner (LE_CMD_SET_TUNER_INPUT) ----
   *
   * Off by default and off whenever a_tuner_input < 0, which is the whole
   * cost model: a console that never opens the Tuner face runs one atomic
   * load per block and nothing else.
   *
   * The detector is NOT run at the device rate. Pitch needs no bandwidth above
   * ~1.5 kHz, and YIN costs (lags x integration), so the tapped channel is
   * boxcar-averaged LE_TUNER_DECIM samples at a time and analysed at
   * sr/LE_TUNER_DECIM. A boxcar of exactly the decimation factor puts its
   * first null on the decimated rate, which is where aliasing would fold in
   * from — cheap and self-anti-aliasing. */
  _Atomic int32_t a_tuner_input;   /* hardware channel, or -1 = off */
  /* Inputs whose monitors the tuner silences (LE_CMD_SET_TUNER_MUTE); 0
   * whenever a_tuner_input < 0. Written by the audio thread only. */
  _Atomic uint32_t a_tuner_mute_mask;
  _Atomic uint32_t a_tuner_hz_bits;   /* float: 0 = no pitch this frame */
  _Atomic uint32_t a_tuner_conf_bits; /* float 0..1 */
  /* RT-only decimation + analysis state; touched on the audio thread alone. */
  float tuner_win[LE_TUNER_WIN]; /* decimated analysis window */
  /* Device-rate ring feeding the refinement pass. CIRCULAR, not a shifting
   * FIFO: sliding 2048 floats down by one every frame moved 8188 bytes per
   * frame (~786 MB/s at 96 kHz) and doubled the whole callback's mean cost
   * whenever the Tuner face was open. A write index costs one store instead;
   * the reader pays two memcpys, once per detection rather than once per
   * frame. le_tuner_raw_window is the only read side, and it hands back
   * exactly the window the FIFO used to. */
  float tuner_raw[LE_TUNER_RAW];
  int tuner_raw_pos;  /* next write index — and, once full, the oldest sample */
  int tuner_raw_fill; /* samples written into tuner_raw; saturates at RAW */
  int tuner_fill;     /* samples written into tuner_win */
  float tuner_acc;    /* boxcar accumulator */
  int tuner_acc_n;    /* samples in the accumulator */
  le_tuner_pass tuner_pass; /* the sliced detection in flight, if any */
  /* Loop-indexed visualization (float bits), refreshed as each playhead sweeps.
   * a_loop_viz spans one master loop of mixed output; a_track_viz spans that
   * track's full recorded length, including multiples and divisions. */
  _Atomic uint32_t a_loop_viz[LE_VIZ_POINTS];
  _Atomic uint32_t a_track_viz[LE_MAX_TRACKS][LE_VIZ_POINTS];
  /* The latency state and the request it belongs to, in one word
   * (request << 32 | state) so a reader never pairs one measurement's state
   * with another's request (le_latency_publish). */
  _Atomic uint64_t a_latency_word;
  _Atomic uint64_t a_latency_ms_bits;
  /* Bumped by every device loss (le_engine_mark_device_lost and the backend's
   * notification); a measurement that sees it move is cancelled. */
  _Atomic uint32_t a_device_losses;

  /* Per-input live monitors: one independent route per hardware input. Each
   * sounds iff its a_enabled is set (a loopback measurement clears them all to
   * break the cable feedback loop; a fresh start restores defaults). */
  le_monitor_input monitors[LE_MAX_MONITORED_INPUTS];

  /* ---- Instruments (#1197; engine_instruments.c) ----
   * `synth` is allocated at create and re-initialised by every configure or
   * reopen (device closed); afterwards only the audio thread touches it.
   * `inst_bus` holds LE_MAX_INSTRUMENTS stereo buses, slot-major: slot k's
   * left plane is LE_INST_BUS_FRAMES floats at k * LE_INST_BUS_CHANNELS *
   * LE_INST_BUS_FRAMES, its right plane follows (le_instrument_bus).
   * Allocated with the engine. */
  struct le_synth* synth;
  float* inst_bus;
  /* SEG-109: each device of le_inst_devices (instrument_devices.h) keeps
   * one instance per slot, LE_MAX_INSTRUMENTS of them in one allocation,
   * like `synth`; dev[i] is entry i's. A slot renders a device while it
   * plays it, and while the voices it leaves at a change fade. */
  void* dev[LE_INST_DEVICE_COUNT];
  /* Whether slot k's instance of entry i may differ from a freshly
   * initialised one: set on the audio thread when the slot is given that
   * device (a plain store; nothing reaches an instance's state before
   * that), cleared by the reset that re-initialises it. Only an instance
   * used since its last init, or every one when the rate changes, is
   * re-initialised by a configure (a device's init is costly), and the
   * callback's per-block scans (voice budget, render, counters) skip an
   * unused one: it holds no voice. `inst_dev_rate` is the rate they were
   * last initialised at. Cleared only with no callback (create, configure,
   * reopen). */
  uint8_t inst_dev_used[LE_MAX_INSTRUMENTS][LE_INST_DEVICE_COUNT];
  int32_t inst_dev_rate;
  /* audio thread: the last tempo there was, which they keep without one */
  float inst_tempo;
  /* audio thread: the device each slot plays (LE_INST_DEVICE_*) */
  int32_t inst_device[LE_MAX_INSTRUMENTS];
  /* audio thread: the slots whose inst_device is not LE_INST_DEVICE_NONE, a
   * bit each, so a MIDI release visits only those */
  uint32_t inst_device_slots;
  /* audio thread: whether the notes have a room, so they may wait in the line
   * of instrument_budget.h. Here, as every MIDI message asks. */
  int inst_notes_timed;
  /* audio thread: the start counter every instrument numbers its voices
   * from (le_synth_share_clock, le_drift_share_clock), so the voice budget
   * can find the oldest voice across them */
  uint64_t inst_clock;
  /* what holds the notes to the time the app gives them (instrument_budget.h),
   * allocated like `synth` */
  struct le_budget* inst_budget;
  /* SEG-109: the effects each slot's bus passes (instrument_fx.h) */
  le_fx_slot inst_fx[LE_MAX_INSTRUMENTS];
  /* audio thread: whether this block's buses hold this block's audio (0 for
   * a block larger than the scratch, whose instrument sources then read
   * silence) */
  int inst_bus_live;
  /* control thread: the patch last requested per slot (-1: none), the
   * posting sequence, and the event rings' storage */
  int32_t inst_patch_requested[LE_MAX_INSTRUMENTS];
  /* and the device (LE_INST_DEVICE_*; 0: none), SEG-109, with the sequence
   * number of the LE_INST_SET_DEVICE that asked for it */
  int32_t inst_device_requested[LE_MAX_INSTRUMENTS];
  uint32_t inst_device_request[LE_MAX_INSTRUMENTS];
  uint32_t inst_seq;
  /* the highest posted sequence, published after each push (release): the
   * callback applies only events at or below it, so both rings give it one
   * consistent cut (a note-off never applies before its own note-on) */
  _Atomic uint32_t a_inst_seq_pub;
  le_inst_ring inst_ring;
  le_inst_ring inst_release_ring;
  le_inst_event inst_ring_storage[LE_INST_EVENT_CAPACITY];
  le_inst_event inst_release_storage[LE_INST_RELEASE_CAPACITY];
  /* parameters: the control thread stores the bits and the patch they are
   * for, then bumps the slot's revision; the callback applies a changed
   * revision once per block, only to that patch */
  _Atomic uint32_t a_inst_param_bits[LE_MAX_INSTRUMENTS][3];
  _Atomic int32_t a_inst_param_patch[LE_MAX_INSTRUMENTS]; /* the stamp */
  _Atomic uint32_t a_inst_param_rev[LE_MAX_INSTRUMENTS];
  uint32_t inst_param_seen[LE_MAX_INSTRUMENTS]; /* audio thread */
  /* a device's parameters (SEG-109), the same way: the bits, the device
   * request they are for (its LE_INST_SET_DEVICE's sequence number), the
   * revision */
  _Atomic uint32_t a_dev_param_bits[LE_MAX_INSTRUMENTS][LE_INST_DEVICE_MAX_PARAMS];
  _Atomic uint32_t a_dev_param_request[LE_MAX_INSTRUMENTS];
  _Atomic uint32_t a_dev_param_rev[LE_MAX_INSTRUMENTS];
  uint32_t dev_param_seen[LE_MAX_INSTRUMENTS]; /* audio thread */
  /* audio thread: the request each slot's device plays, and whether its
   * values wait for the fade of the voices the request cut */
  uint32_t dev_request[LE_MAX_INSTRUMENTS];
  int dev_values_wait[LE_MAX_INSTRUMENTS];
  /* published by the callback, read by the snapshot */
  _Atomic int32_t a_inst_device[LE_MAX_INSTRUMENTS];
  /* published by the callback, read by the snapshot */
  _Atomic int32_t a_inst_patch[LE_MAX_INSTRUMENTS];
  _Atomic int32_t a_inst_voices[LE_MAX_INSTRUMENTS];
  _Atomic uint32_t a_inst_peak_bits[LE_MAX_INSTRUMENTS];
  _Atomic uint32_t a_voices_stolen;
  _Atomic uint32_t a_voices_stolen_hard;
  _Atomic uint32_t a_synth_epoch;
  _Atomic uint32_t a_inst_events_refused;
  _Atomic uint32_t a_inst_fallback_blocks;
  _Atomic uint32_t a_inst_sustain_refused;
  /* bit k: a sustain contributor holds slot k (a CC64, a pedal ...) */
  _Atomic uint32_t a_inst_sustain_mask;
  /* MIDI routes (#1197 Part 2c): two tables, the control thread writes the
   * one the callback is not using and flips `a_inst_routes_live`; the
   * callback acknowledges in `a_inst_routes_seen` at block start. */
  le_inst_routes inst_routes[2];
  /* Per table, which channels any remap covers for each port, kind (note,
   * CC) and number (bit c: MIDI channel c + 1). Built with its table on the
   * control thread, so a message no remap can match skips the remap scan of
   * every instrument. */
  uint16_t inst_remap_index[2][LE_MAX_MIDI_PORTS][2][128];
  /* and which instruments carry such a remap (bit k: instrument k), and
   * where in each instrument's list the first one sits, so an admitted
   * message starts its scan there on those instruments only */
  uint8_t inst_remap_insts[2][LE_MAX_MIDI_PORTS][2][128];
  uint8_t inst_remap_first[2][LE_MAX_INSTRUMENTS][LE_MAX_MIDI_PORTS][2][128];
  /* and which instruments listen to each port and channel (bit k:
   * instrument k, MIDI on, its port, its channel or omni), so a message
   * visits only the instruments it can reach instead of all of them */
  uint8_t inst_listen[2][LE_MAX_MIDI_PORTS][16];
  _Atomic int32_t a_inst_routes_live;
  _Atomic int32_t a_inst_routes_seen;
  /* audio thread: this block's table and remap index, and the port that
   * last set each instrument's bend, modulation and pressure (-1: none), so
   * a port that goes away resets only its own */
  const le_inst_routes* inst_routes_active;
  const uint16_t (*inst_remap_active)[2][128];
  const uint8_t (*inst_remap_insts_active)[2][128];
  const uint8_t (*inst_remap_first_active)[LE_MAX_MIDI_PORTS][2][128];
  const uint8_t (*inst_listen_active)[16];
  int8_t inst_expr_port[LE_MAX_INSTRUMENTS][3];

  /* ---- Input clip ("HOT") detector (input clip, S2) ---- *
   * Always on, no params, RAW path (see the LE_CLIP_* doc in
   * segno_engine_api.h). clip_run / clip_hold_until are AUDIO-THREAD-LOCAL:
   * the consecutive-rail-sample count carried across blocks, and the absolute
   * engine frame (a_frames timeline) each input's HOT bit expires at.
   * a_input_clip_mask is the published truth le_engine_get_snapshot reads —
   * recomputed and stored once per processed block. All reset at configure
   * (the device is closed there, so the plain fields are race-free). */
  int32_t clip_run[LE_MAX_CHANNELS]; /* device channels only (#1197) */
  uint64_t clip_hold_until[LE_MAX_CHANNELS];
  _Atomic uint32_t a_input_clip_mask;

  /* The sound-activated trigger's detector high-pass (#1623,
   * LE_TRIGGER_HP_HZ): two biquad sections' coefficients {b0, b1, b2, a1, a2}
   * for the configured rate, and each input's section states (transposed
   * direct form II). Runs on every real input every frame, so an arm never
   * meets a cold filter. Set at configure; AUDIO-THREAD-LOCAL after. */
  float trig_hp_c[2][5];
  float trig_hp_z[LE_MAX_CHANNELS][2][2];

  /* Output buses (slice 3b): bus k is the pair (2k, 2k + 1); see
   * le_fx_bus's doc for the chain's place in the frame. Bus 0's chain is
   * what the app calls the Master insert. */
  le_output_bus outputs[LE_MAX_OUTPUT_BUSES];

  /* The All tracks recorded-mix chain (slice 3e). The accepted design: "the
   * single shared chain applied after the loop tracks are combined", ahead of
   * live monitoring and the click, and NOT the output bus — an output chain
   * processes every source routed to it, this one processes the recorded
   * tracks alone.
   *
   * One published config, N DSP instances. Since slice 3b every source picks
   * its own destinations, so "the combined recorded mix" is a per-destination
   * quantity: track 1 on Main and track 2 on Monitor are two different mixes,
   * and one shared instance would have to send each track's audio to the
   * other's jacks. So the chain the player edits is `all_tracks`, and it runs
   * once per output bus over the recorded contribution to THAT bus, on
   * `all_tracks_fx[bus]`. `all_tracks.fx` is unused: the config is shared,
   * the filter memory cannot be.
   *
   * Topology keys off EMPTINESS, exactly like the track bus: an empty chain
   * leaves the per-track routing path bit-identical to the pre-slice-3e
   * engine, so this stage costs nothing until something is put on it. */
  le_fx_bus all_tracks;
  le_fx_state all_tracks_fx[LE_MAX_OUTPUT_BUSES];
  /* Advances on every applied LE_CMD_CUT_SOUND; published as
   * le_snapshot.tail_reset_rev. */
  _Atomic uint32_t a_tail_reset_rev;
  /* le_perf_set_follow_output: 1 = the master capture is tapped after the
   * bus's level/balance/mono/mute, 0 = after its chain only. */
  _Atomic int32_t a_perf_follow_output;

  /* Looper transport (master). */
  _Atomic int32_t a_master_len;
  _Atomic int32_t a_master_pos;

  /* Tempo grid (published — see le_snapshot's trailing tempo block). The
   * SETTINGS (tempo/signature/sync/quantize_div/source) are seeded in
   * le_engine_create and persist across configure; the loop-derived state
   * (loop_bars, current_beat) is transient and reset per session. All default
   * to grid-off values so the untouched engine is bit-identical to the
   * tempo-free build. */
  _Atomic uint32_t a_tempo_bpm_bits; /* float bits; 0 = unset (source none) */
  _Atomic int32_t a_ts_num;          /* default 4 */
  _Atomic int32_t a_ts_den;          /* 4 or 8; default 4 */
  _Atomic int32_t a_sync_tempo;      /* default 1 */
  _Atomic int32_t a_quantize_div;    /* le_grid_div; default 0 = off */
  _Atomic int32_t a_tempo_source;    /* le_tempo_source; default 0 = none */
  _Atomic int32_t a_loop_bars;       /* whole bars in the master loop; 0 none
                                      * or not whole bars (see a_loop_beats) */
  _Atomic int32_t a_loop_beats;      /* whole beats (denominator notes) in the
                                      * master loop, the grid's own count; 0
                                      * none (#1168: a Divide of a sole 1- or
                                      * 3-bar loop keeps 2 or 6 beats) */
  _Atomic int32_t a_current_beat;    /* 0..ts_num-1; loop-driven, or click/
                                      * count-in-driven while those free-run */

  /* Click + count-in (A2, published — see le_snapshot's trailing click block).
   * The SETTINGS (mode/mask/volume/bars) are seeded in le_engine_create and
   * persist across configure, exactly like the tempo settings above; the
   * counting state (a_counting_in / a_count_in_beats_left) is transient. All
   * default to click-off values (mode off, mask 0 = unrouted, count-in 0 =
   * off) so the untouched engine is bit-identical to the click-free build. */
  _Atomic int32_t a_click_mode;         /* le_click_mode; default 0 = off */
  _Atomic uint32_t a_click_mode_revision;
  _Atomic int32_t a_click_mode_result;
  uint32_t click_mode_posted_revision; /* sole control producer */
  uint64_t click_mode_command; /* command publication reserves one request */
  uint32_t click_mode_publish_revision; /* callback completion at block tail */
  int click_mode_publish_pending;
  _Atomic uint32_t a_click_mask;        /* output bitmask; default 0 = unrouted */
  _Atomic uint32_t a_click_volume_bits; /* float bits, 0..LE_MAX_GAIN; def. 1 */
  _Atomic uint32_t a_click_pan_bits;    /* float bits, -1..1; default 0 */

  /* Backing player (#1200; segno_engine_api.h has the contract). SETTINGS:
   * direct stores, seeded once in le_engine_create and persisting across
   * configure like the click settings. PUBLISHED: written by the callback at
   * the end of every block that ran the voice, read by le_engine_backing_state.
   * a_backing_epoch bumps in le_engine_reset_runtime (configure and reopen). */
  _Atomic uint32_t a_backing_mask;
  _Atomic uint32_t a_backing_level_bits; /* 0..LE_MAX_GAIN, default 1 */
  _Atomic uint32_t a_backing_pan_bits;   /* -1..1, default 0 */
  _Atomic int32_t a_backing_end_mode;    /* le_backing_end */
  _Atomic uint32_t a_backing_epoch;
  _Atomic int32_t a_backing_item, a_backing_next_item, a_backing_transport;
  _Atomic int32_t a_backing_position, a_backing_frames, a_backing_last_end;
  _Atomic uint32_t a_backing_end_count;
  /* Audio -> control return of finished buffers: the callback stores a
   * buffer it will never read again into an empty slot (release); the control
   * thread exchanges each slot back to NULL and frees what it finds. Never
   * full: the engine owns at most LE_BACKING_MAX_BUFFERS buffers in total. */
  struct le_backing_buffer* _Atomic a_backing_dead[LE_BACKING_MAX_BUFFERS];
  /* Transit, for the registry's NOT_READY-or-CAPACITY answer: the callback
   * counts every buffer-carrying load or stage it applied (release, after
   * handing back what it replaced), and flags while the fade voice owns a
   * replaced buffer (cleared, with release, after handing it back). The
   * control thread counts what it posted (backing_posted). */
  _Atomic uint32_t a_backing_applied;
  _Atomic int32_t a_backing_fade_owns;
  uint32_t backing_posted;
  /* Control-thread registry of every buffer the engine owns (in the ring,
   * held by the callback, or returned and not yet freed). */
  struct le_backing_buffer* backing_owned[LE_BACKING_MAX_BUFFERS];

  /* Library audition voice (#1178; contract in segno_engine_api.h,
   * ownership in engine_audition.c). The same buffer type and the same
   * hand-back as the backing: the callback stores a buffer it will never
   * read again in an a_audition_dead slot, the control thread frees it.
   * PUBLISHED at the end of every block that ran the voice. */
  struct le_backing_buffer* _Atomic a_audition_dead[LE_AUDITION_MAX_BUFFERS];
  struct le_backing_buffer* audition_owned[LE_AUDITION_MAX_BUFFERS];
  _Atomic int32_t a_audition_frames, a_audition_position, a_audition_outputs;
  _Atomic uint32_t a_audition_epoch;
  /* Callback-published exclusive recording-start choice: positive = count-in
   * measures, 0 = neither, -1 = sound start. One load reports a coherent pair. */
  _Atomic int32_t a_record_start;
  _Atomic uint32_t a_record_start_revision;
  _Atomic int32_t a_record_start_result;
  uint32_t record_start_posted_revision;
  uint64_t record_start_command; /* same width as commands_posted/published */
  uint32_t record_start_publish_revision;
  int record_start_publish_pending;
  _Atomic int32_t a_counting_in;        /* 0/1: a count-in is in progress */
  _Atomic int32_t a_count_in_beats_left; /* countdown beats remaining; 0 idle */

  /* Looper mode (B2a, D4, published — see le_snapshot's trailing looper-mode
   * block). A SETTING, seeded once in le_engine_create and persisting across
   * configure exactly like the tempo/click settings above (not reset per
   * session, and not reset by clear-all either — no engine-side "revert to
   * Multi" event exists). Default MULTI (0) so an untouched engine is
   * the default for a fresh rig. The callback rejects switches over capture,
   * pending arms, playing takes, or spans that cannot fit the target mode
   * (le_looper_mode_switch_blocked, engine_process.c). */
  _Atomic int32_t a_looper_mode; /* le_looper_mode; default 0 = MULTI */
  /* Song and Band section handoff (#1077, #1323), audio-thread owned; reset
   * off the callback only while it is stopped (configure, create, stop).
   * song_source is the section that was sounding when the request was
   * accepted, never the UI selection; song_target starts at its next lap
   * edge (Band: the primary's next loop top at or after it). song_record
   * says the request is a Record (its arm waits on the target with
   * pending_trigger 3) rather than a Play. song_elapsed counts the frames
   * the source has sounded with a length since; song_edge latches that
   * Band's source has reached its lap end, and 2 that it stopped there: the
   * loop then runs on to the top alone. One packed word publishes the
   * request: bits 0..6 target + 1 (0 = none), bit 7 the Record kind, upper
   * 24 bits the fraction played, so a reader never pairs one request's
   * target with another's kind or progress. */
  int32_t song_source, song_target;
  int64_t song_elapsed;
  _Atomic uint32_t a_song_queue;
  /* The Song section that sounded most recently (#1077), -1 for none. It
   * survives a Stop, so Play All can start it again; it is forgotten when
   * that track empties, on a mode switch, configure and create, and never
   * saved with a session. Audio-thread owned; a_song_last publishes it. */
  int32_t song_last;
  _Atomic int32_t a_song_last;
  /* Control posts mode/crown/defining-record commands; callback acknowledges
   * every outcome.
   * Recovery waits until their actual clock policy is known. */
  _Atomic uint32_t a_mix_revision;
  uint32_t clock_commands_posted;
  _Atomic uint32_t a_clock_commands_applied;
  /* All accepted commands: control owns posted, callback owns applied.
   * Published is released only after the block's snapshot values are stored,
   * so session capture cannot mistake dequeued for applied/published. */
  /* Control-only ticket of the last batch that may activate prepared lanes.
   * a_commands_published releases it after the entire callback, on success
   * or refusal. Configure resets it with the command counters. */
  uint64_t lane_growth_command;
  uint64_t input_routing_command; /* fresh Sound admission reads only applied routes */
  uint64_t fade_lifetime; /* control-owned; binds every Fade image install */
  /* Checked per-track requests with a callback verdict (Fade, Reverse): one
   * request id per admission, never reused; the receipt holds the posting
   * ticket and the result the callback stores (le_engine_read_request_result). */
  uint64_t next_request;
  struct {
    uint64_t request, command;
    _Atomic int32_t result;
  } receipts[LE_RING_CAPACITY];
  /* Global Speed (#1179): the callback's factor (numer/denom of 1/2, 1, 2, 4,
   * 8), published for the snapshot. Control's view while SET_SPEED commands
   * are in flight, like Reverse's: the count posted, the factor they predict
   * (speed_pending_one: whether it is 1x) and the callback's count processed
   * (accepted or refused), released after the published factor. The
   * published factor is ONE atomic, numer << 8 | denom (le_speed_pack), so
   * a reader never sees the numerator of one factor with the denominator of
   * another. */
  int32_t speed_numer, speed_denom;
  _Atomic int32_t a_speed_ratio;
  uint32_t speed_posted;
  int32_t speed_pending_one;
  _Atomic uint32_t a_speed_applied;
  /* Transpose's global bypass (#1179 Part 3a): callback-owned, published,
   * with control's in-flight view like Speed's. */
  int32_t transpose_bypass;
  _Atomic int32_t a_transpose_bypass;
  /* Audio & tempo follow (#1179 Part 4a): the default every track inherits
   * (0 = keep the recorded speed), callback-owned and published; the tempo
   * the takes were recorded at and the master length it measured, latched
   * when a master is defined, committed or its tempo restored, cleared with
   * the last take. A return to within LE_TEMPO_SNAP_BPM of the recorded
   * tempo restores the recorded tempo and length exactly. The clock's
   * position after a retime keeps its fractional part (retime_frac, valid
   * while the clock is still retime_len long), so a run of retimes does not
   * drift the song's phase a frame at a time. A new reference
   * (le_tempo_latch) clears retime_len. */
  int32_t follow_tempo;
  _Atomic int32_t a_follow_tempo;
  /* Quantize (SEG-306): the default every track inherits
   * (le_loop_quant_pack), and 1 while all play as played. The callback's. */
  _Atomic int32_t a_loop_quantize;
  _Atomic int32_t a_loop_quantize_bypass;
  /* The Pitch default every track inherits (#1179 Part 4a-ii): 0 Unchanged
   * (the plan's default), 1 Follows speed. */
  int32_t pitch_follows;
  _Atomic int32_t a_pitch_follows;
  _Atomic uint32_t a_recorded_tempo_bits;
  float rec_bpm; /* kept through an all-empty reset for a Clear Undo */
  /* A derived tempo the all-empty reset took away (SEG-117), kept for the
   * Clear Undo that brings its takes back; 0 when there is none. Audio
   * thread only. */
  float cleared_bpm;
  int32_t cleared_free; /* cleared_bpm went in Free or Song, where only a tempo
                         * cleared there comes back with a take (SEG-225) */
  int32_t rec_master_len;
  _Atomic int32_t a_rec_master_len; /* published for the snapshot */
  int32_t retime_len;
  /* The shared loop's length when it last went dormant (an all-empty reset,
   * a switch into Free or Song): what every a_back_lap counts on until a loop
   * runs again (SEG-211). */
  _Atomic int32_t a_dormant_len;
  /* a_back_lap for the Bounce result a Redo would bring back to an EMPTY
   * track. It has its own, because an Undo may bring back the take cleared
   * before that Bounce instead. Only one such Redo can be reached: a Clear
   * drops the Redo branch. While the result is live, its lap when it went
   * onto the empty track, which le_hist_entry.over_lap is measured by in Free
   * and Song. */
  _Atomic int32_t a_bounce_lap[LE_MAX_TRACKS];
  double retime_frac;
  uint32_t bypass_posted;
  int32_t bypass_pending;
  _Atomic uint32_t a_bypass_applied;
  /* Callback-only: image publication invalidates the current frame snapshots.
   * Beside the 32-bit fields above, so it fills their padding: that keeps
   * the limiter's peak-hold state below from moving `tracks` (#1374). */
  uint32_t capture_image_dirty;
  uint64_t commands_posted;
  uint64_t commands_applied;
  _Atomic uint64_t a_commands_published;

  /* Primary track (B3, D18, published — see le_snapshot's trailing block).
   * -1 = none (default). A SETTING seeded once in le_engine_create and
   * persisting across configure exactly like a_looper_mode above, and
   * (unlike per-track content) NOT reset by handle_clear — a crowned track
   * being cleared to EMPTY does not un-crown it (D18: the designation
   * survives; only an explicit re-crown, LE_CMD_CROWN_PRIMARY, changes it).
   * Meaningful only in Sync/Band; see le_sync_quantize_active below. */
  _Atomic int32_t a_primary_track;

  /* Band's rhythm tracks (SEG-203, published as le_snapshot.rhythm_mask): bit
   * c marks track c as one that always plays; every other track is a section,
   * one at a time (le_section). A SETTING: seeded once in le_engine_create
   * (track 1) and kept across configure. The control thread writes it and the
   * callback reads it, with no command between them, because it touches no
   * take and starts or stops nothing. */
  _Atomic uint32_t a_rhythm_mask;

  _Atomic int32_t a_record_offset; /* latency compensation in frames */

  /* Global master output gain (float bits, 0..1), applied post-mix to the final
   * output. Written by the control thread (LE_CMD_SET_MASTER_GAIN), read once
   * per process() on the audio thread. Unity (1.0) by default / on configure. */
  _Atomic uint32_t a_master_gain_bits;

  /* Master peak limiter, applied post-gain to the additive mix so the summed
   * output (many tracks + overdub layers + monitoring) cannot hard-clip in the
   * driver. Feed-forward, no lookahead: a ~50 ms peak hold, ~2 ms smoothed
   * attack with a brickwall clamp at the ceiling, ~50 ms release (#725;
   * master_bus_frame). OFF by
   * default so the deterministic native tests see the raw mix; the app
   * enables it. ceiling is float bits in (0,1]. */
  _Atomic int32_t a_limiter_enabled;
  _Atomic uint32_t a_limiter_ceiling_bits;
  float lim_gain; /* audio-thread-local smoothed gain reduction (1 = no cut) */
  /* The limiter's peak hold (#725), audio-thread-local: the lowest target gain
   * seen in the current hold window and in the previous one, and the frames
   * counted into the current window. The gain follows the lower of the two,
   * so it holds through the troughs between a waveform's peaks instead of
   * releasing there. All three rest at 1 / 1 / 0. */
  float lim_hold_cur;
  float lim_hold_prev;
  int32_t lim_hold_count;

  /* Overdub feedback: the existing loop content at the write head is scaled by
   * this before the new input is layered in, so stacked overdubs can't grow
   * without bound. Unity (1.0) by default == the classic additive overdub (and
   * what the native tests assert); < 1.0 decays older layers. Float bits. */
  _Atomic uint32_t a_overdub_fb_bits;

  /* Performance-recording capture: published status atomics (le_snapshot's
   * whole surface for this slice) plus the RT-owned ring set/config in `perf`
   * (le_perf_capture above). */
  _Atomic int32_t a_perf_armed;
  _Atomic uint64_t a_perf_frames;
  _Atomic uint32_t a_perf_overruns;
  /* Frames of pure silence the drain thread SUBSTITUTED into the capture
   * files because the audio it should have written never arrived
   * (perf_drain.c's le_pd_catch_up). Distinct from a_perf_overruns, which
   * counts frames the AUDIO thread failed to enqueue on a full ring: a ring
   * overrun always produces a zero-fill, but a zero-fill does not imply a
   * ring overrun — anything that leaves a capture file short of
   * a_perf_frames lands here (a frame the taps never pushed, a drain cycle
   * that read the elapsed count out of step). Those non-overrun zero-fills
   * were the silent half of #710: period-exact runs of digital silence in a
   * take that reported a clean overrun_count. Counted in FRAMES rather than
   * events because that is what a listener hears, and SUMMED OVER THE
   * CAPTURE'S FILES (master + every monitored input) rather than over the
   * timeline — one drain cycle can leave several stems short by different
   * amounts, and there is no single "the gap" to report. Its only load-
   * bearing reading is therefore zero vs non-zero; the sidecar's
   * `overrun_gaps` keeps per-file positions (capped at LE_PD_MAX_GAPS) while
   * this total never saturates. Written by the drain thread, read by the
   * snapshot — hence atomic. */
  _Atomic uint64_t a_perf_zero_filled_frames;
  /* Perf-log ring drops (part 3), tracked separately from a_perf_overruns
   * (the PCM-ring overrun count from part 1) — a dropped log entry and a
   * dropped audio sample are different failure modes worth telling apart in
   * a native test. Their sum is performance.json's `log_overruns` (SEG-50); not
   * surfaced via le_snapshot. */
  _Atomic uint32_t a_perf_log_overruns;
  _Atomic uint32_t a_perf_log_ctrl_overruns;
  /* Retired-layer staging drops (part 5) — an image that gets no file: the
   * staging ring was full (LE_LAYER_STAGING_RING_CAPACITY), or the loop was
   * to be written and there was no memory for a copy (engine_image.h). As
   * the two atomics above: not surfaced via le_snapshot yet. */
  _Atomic uint32_t a_perf_layer_overruns;
  /* Ring seconds the most recent arm granted (#1198), for the snapshot. */
  _Atomic int32_t a_perf_ring_seconds;
  /* Take accounting (#1198), all reset by le_perf_arm. The stop reason is an
   * le_perf_stop_reason, moved from NONE once, by whichever stop happens
   * first (the drain's own, or disarm/reconfigure). Bytes written and overs
   * are the drain's running totals. The first dropped frame is written only
   * by the audio thread (a ring that could not take a frame), before the
   * RELEASE add of a_perf_frames that publishes the block. */
  _Atomic int32_t a_perf_stop_reason;
  _Atomic uint64_t a_perf_bytes_written;
  _Atomic uint64_t a_perf_overs;
  _Atomic uint64_t a_perf_first_drop_frame;
  /* Checkpoints of the current take that could not be written (#1198 D4). */
  _Atomic uint32_t a_perf_checkpoint_failures;
  /* Blocks in which the backing (#1200) reached the captured bus while
   * armed: the master holds backing audio no stem reproduces. Reset at arm. */
  _Atomic uint32_t a_perf_backing_blocks;
  le_perf_capture perf;
  /* The offline render worker (perf_render.h, part 7) — independent of the
   * capture above: a render reads only a finalized capture directory from
   * disk, never live engine state or the device, so it runs whether or not
   * this engine is armed and goes on through a reconfigure, which resets
   * `perf` (#1747). Opaque here (perf_render.c owns the definition). NULL
   * when no render is active; le_engine_destroy cancels it. */
  struct le_perf_render* perf_render;
  /* The remake of one track of a take (le_perf_remake_begin), beside it and
   * apart from the live engine in the same way. NULL until the first. */
  struct le_perf_render* perf_remake;
  /* The worker that writes a recording's listening copy (perf_loudness.h),
   * apart from the live engine in the same way. NULL until the first. */
  struct le_perf_loudness* perf_loudness;

  /* Tracks. */
  le_track tracks[LE_MAX_TRACKS];
  int32_t track_count;

  /* Loop-stage wet cache (FX v3 part 2): opaque control/worker state owned by
   * engine_cache.c (scheduler bookkeeping, job queue, the single render
   * worker [B6]) — the same opaque-pointer shape as perf.drain/perf_render.
   * NULL until le_cache_init (end of configure); torn down (worker JOINED
   * before any pool or wet-buffer free [R2]) by le_cache_shutdown from
   * le_engine_stop, the top of le_engine_configure, and le_engine_destroy.
   * The audio thread never touches this pointer — its whole cache surface is
   * le_lane.a_wet + le_track.a_audio_rev. a_fx_cache_cap is the configurable
   * memory budget in BYTES (entries at 2x frames, toggled pairs, and
   * in-flight enqueue copies all count); 0 disables caching outright.
   * Seeded for the rate at every configure (le_cache_seed_cap), unless
   * le_engine_set_fx_cache_cap set it: [fx_cache_cap_set]. */
  struct le_fx_cache* cache;
  _Atomic int64_t a_fx_cache_cap;
  int fx_cache_cap_set;

  /* The shared render recipe (#1202, engine_render.c): at most one job.
   * render_job is control-owned; render_retired holds a cancelled job until
   * the cache worker is provably out of it. a_render_runnable is the
   * pointer the worker reads, a_render_worker_busy its in-use flag (both
   * seq_cst so a retirement can never free a job the worker still holds). */
  struct le_render_job* render_job;
  struct le_render_job* render_retired;
  /* Bounce groups (#1202): one id per bounce, never 0. */
  uint32_t bounce_next_group;
  le_render_freeze render_freeze;
  struct le_render_job* _Atomic a_render_runnable;
  _Atomic int32_t a_render_worker_busy;
  uint32_t render_next_id;

  /* Command ring + pre-allocated backing storage. */
  le_ring ring;
  /* Control-owned prepared hosts and admitted recipe bundles. Callback only
   * reads immutable bundles; commands/image publication releases their use. */
  le_plugin_slot* prepared_plugins[LE_MAX_TRACKS * LE_MAX_LANES * LE_FX_MAX];
  struct le_prepared_fx* pending_fx_edits;
  struct le_prepared_fx* record_fx_prepared; /* producer-local during admission */
  le_command ring_storage[LE_RING_CAPACITY];

  /* Event ring: the reverse direction (audio thread = producer, control thread
   * = consumer), carrying LE_EVT_LAYER_RETIRED — the pool slot of a completed
   * overdub-pass snapshot for the control thread to push onto that track's undo
   * stack. Same SPSC ring type; the roles are simply swapped. Drained at the
   * top of le_engine_get_snapshot (the UI poll) and of the transport calls. */
  le_ring evt_ring;
  le_command evt_storage[LE_RING_CAPACITY];

  /* Configuration. */
  int sample_rate;
  int in_channels;  /* hardware capture channels */
  int out_channels; /* hardware playback channels */
  int32_t max_loop_frames;
  int32_t fx_delay_frames; /* per-slot delay-line capacity (1 s @ sample rate) */

  /* Audio-thread-local transport. */
  le_loop_clock clock;
  uint64_t loop_iteration; /* free-running count of base-loop wraps */
  /* Audio-thread-local edge latch for the mid-capture transport hold
   * (#262). Set when advance_transport_frame's all-idle branch first pins the
   * clock to 0 and cleared when the transport is active again, so exactly one
   * LE_PLOG_TRANSPORT_HELD fact is logged per hold episode instead of one per
   * held frame. Pure transport state (tracked whether or not armed); the
   * logging itself is gated by le_plog_push's armed check. */
  int transport_held;

  /* Audio-thread-local tempo state. frame_clock is a running frame counter
   * (advanced once per process call by the block size — tap timing needs only
   * block granularity because taps arrive via the ring, which drains at block
   * start). grid_total_beats > 0 iff a loop-driven beat grid is live
   * (a_loop_beats); grid_prev_beat is the last published beat index
   * (-1 re-arms publication at the next frame, which sounds only a beat that
   * begins there; LE_GRID_BEAT_NOW sounds the beat under way). */
  uint64_t frame_clock;
  uint64_t last_tap_frame;
  int has_tap;
  int32_t grid_total_beats;
  int32_t grid_prev_beat;

  /* Audio-thread-local click voice (A2): one synthesized sine burst
   * (1000/1500 Hz, 30 ms linear decay) retriggered on each audible beat.
   * click_remaining > 0 while a burst is decaying; click_grid_gate is last
   * frame's loop-locked gate (a rise re-arms grid_prev_beat so the current
   * beat clicks immediately). The free-running scheduler (click_free_*) runs
   * the beat phase off the nominal grid while no shared loop exists: the
   * defining recording, and always in Free and Song, where it takes its place
   * from the loop on track click_loop (-1: none plays). It runs while any
   * track does, heard or not, so a click that comes on joins the beat
   * (SEG-318). Once a shared loop exists, grid_beat_frame schedules the
   * click, sync on or off (#1050). */
  int32_t click_remaining;
  int32_t click_len;
  float click_phase;
  float click_freq;
  int click_grid_gate;
  int click_free_running;
  int32_t click_free_frame; /* frames into the current free-run beat */
  int32_t click_free_fpb;   /* frames per beat, refreshed at each beat */
  int32_t click_free_beat;  /* 0..ts_num-1 within the free-run bar */
  int32_t click_free_lead;  /* frames the next free-run began before now */
  int32_t click_loop;

  /* Audio-thread-local backing voices (#1200). `backing_cur` is the loaded
   * buffer and owns it; `backing_fade` is an outgoing sound fading out over
   * the declick ramp, which owns its buffer only when `owns` is set (it may
   * share the loaded buffer after a Pause, Stop or seek); `backing_next`
   * is the staged End = Next buffer and owns it. A ramp counts `ramp_n` of
   * `ramp_len` frames: in on the loaded voice, out on the fade voice. */
  le_backing_voice backing_cur, backing_fade;
  struct le_backing_buffer* backing_next;
  int32_t backing_item, backing_next_item, backing_state;
  uint32_t backing_end_count;
  int32_t backing_last_end;

  /* Audio-thread-local audition voice (#1178): the playing preview, which
   * owns its buffer and its read position; [audition_outputs] is the gated
   * channel set it sounded on in the last block (#1305). */
  struct le_backing_buffer* audition_buf;
  int32_t audition_pos;
  uint32_t audition_outputs;

  /* One frozen stopped-launch deadline, with bounded insertion order. Actions
   * are 0 none, 1 fresh Record, 2 Play, 3 overdub. Members retain their own
   * pending_image/pending_fx until the common downbeat. No callback allocation. */
  int32_t count_in_total;
  int32_t count_in_elapsed;
  int32_t count_in_beats;
  int32_t count_in_beat;
  double count_in_fpb;
  int32_t launch_action[LE_MAX_TRACKS];
  int32_t launch_order[LE_MAX_TRACKS];
  int32_t launch_count;
  int launch_committing;
  /* 1 while a start or a take's end fires after its frame was mixed: a
   * grid-armed fire on the transport step, the count-in downbeat, and an end
   * the record head reaches. A start captures from the NEXT frame, so
   * handle_record stamps its RECORD_START one frame later; an ended take is
   * heard from the next frame (finalize_master's lock position). */
  int fire_after_mix;
  /* 1 while the transport step runs: the record heads have counted the frame
   * it is for (finalize_new_track's lead). */
  int frame_counted;
  uint32_t launch_stopped_mask; /* canceled Play stays stopped during unpark */
  /* One following command drain may cancel only these newly launched actions.
   * An ordinary stopped/playback track has no grace; its older audio survives. */
  int32_t launch_grace[LE_MAX_TRACKS];

  /* MIDI clock sync (#1228 Part 2). The source is a SETTING:
   * applied by LE_CMD_SET_CLOCK_SYNC, persisting across configure.
   * Audio-thread owned: the follower, the applied vector, and the pulse
   * count at the last tempo write. The end of the source port's binding
   * reaches the follower as the drain's REBOUND, a loss while Synced. */
  le_clock_follow clock_follow;
  int32_t clock_source;          /* -1 = Internal, else an input port */
  int32_t clock_follow_transport;
  int32_t clock_loss_policy;
  uint64_t clock_tempo_pulses;
  int32_t clock_tempo_due; /* Synced, and no tempo written since */
  /* Phase lock (#1228 Part 3a, D4): the shared clock follows the master's
   * pulses through crystal drift by slips at the loop top, never by
   * resampling. The anchor pairs a song frame of the shared clock (laps
   * since lock_iter0 times the length, plus the position) with the master's
   * pulse phase at the same moment; at each later loop top the phase the
   * anchor predicts at the session tempo is compared with the master's, and
   * the difference, clamped to 2 ms, moves the shared position under the
   * turn crossfade. Captures defer it to the first loop top after them.
   * Audio-thread owned. */
  le_clock_time clock_time;  /* block start times through a DLL */
  uint64_t clock_now_ns;     /* this block's start, as the drain read it */
  int32_t lock_on;
  int32_t lock_len;          /* the clock length the anchor was taken at */
  double lock_lap;           /* that lap in the master's bars, unrounded */
  uint64_t lock_iter0;
  double lock_s;             /* the anchor's song frame, in those */
  double lock_k;             /* the master's pulse phase there */
  int64_t lock_prev_s;       /* the song frame at the previous block... */
  uint64_t lock_prev_frame;  /* ...and that block's frame_clock */
  uint64_t lock_wrap_iter;   /* the lap the last loop-top check belongs to */
  int32_t lock_slip_due;     /* a loop top passed: check the phase */
  double lock_rest;          /* the error the last loop-top check left... */
  uint64_t lock_rest_iter;   /* ...and its lap: the drift since is the tempo's */
  int32_t lock_off;          /* the master is off the session tempo... */
  uint64_t lock_off_pulses;  /* ...since this pulse count */
  /* Part 3b: the master's tempo changed for real (over 0.05 BPM for a beat),
   * and the loops are to be retimed to it, at most once a bar. */
  int32_t lock_retime;
  uint64_t lock_next_retime; /* not before this pulse count */
  /* The loops do not run at the master's tempo: the change waits for a take,
   * an arm or a count-in to end, or this loop cannot be retimed. */
  int32_t clock_tempo_held;
  uint32_t clock_slips;      /* slips applied since the source was selected */
  int64_t clock_slip_total;  /* their frames, signed */
  /* Follow Play/Stop (#1228 Part 4, D9; engine_clock_transport.inc). A Start
   * or Continue waits for its downbeat, the first pulse after it, then for
   * the captures it ended to close; the loops land where they would be had
   * they started on the downbeat. Audio-thread owned. */
  int32_t clock_action;      /* the byte (0xFA, 0xFB) before its downbeat, 0 */
  int32_t clock_launch;      /* the byte after it, until the loops start, 0 */
  uint64_t clock_bar_ns;     /* the downbeat pulse's time... */
  int64_t clock_bar_k;       /* ...and its index in clock_follow.pulses, kept
                              * right by clock_follow.mark */
  int32_t clock_wait;        /* 1 from the byte until the loops start (or no
                              * pulse has come): takes begun now begin then */
  uint64_t clock_wait_ns;    /* when the byte was drained */
  uint32_t clock_resume;     /* the tracks a Stop stopped, for Continue; while
                              * any is set the stopped rig keeps its place */
  uint32_t arm_seq;          /* arms made so far, to tell the newest */
  int32_t take_whole;        /* not its player ends this take: keep it all */
  /* What a Continue adds to the place kept: from the Stop to the pulse the
   * master goes on with, or the output's latency after a Song Position.
   * clock_hold_k is that pulse's index until the first is known, else -1. */
  double clock_hold_lead;
  int64_t clock_hold_k;
  uint32_t clock_takes;      /* defining takes a Start began, still recording */
  /* From a frame leaving the callback to the output: the negotiated playback
   * buffer, at the engine's rate. Set as the device opens; 0 without one. */
  int32_t output_latency_frames;
  /* The time base the follower measures pulses against: le_now_ns, or a
   * test clock (le_engine_set_now_fn_for_test). Read only while an external
   * source is selected. */
  uint64_t (*now_fn)(void* ctx);
  void* now_ctx;
  /* Published (le_snapshot.clock_*). */
  _Atomic int32_t a_clock_state;
  _Atomic int32_t a_clock_source;
  _Atomic int32_t a_clock_follow_transport;
  _Atomic int32_t a_clock_loss_policy;
  _Atomic uint32_t a_clock_bpm_bits;
  _Atomic int32_t a_clock_out_of_range;
  _Atomic uint32_t a_clock_pulses;
  _Atomic uint32_t a_clock_receipt;
  _Atomic int32_t a_clock_result;
  _Atomic uint32_t a_clock_losses;
  _Atomic int32_t a_clock_tempo_held;
  _Atomic uint32_t a_clock_detaches;
  _Atomic uint32_t a_clock_resume_mask;
  _Atomic uint32_t a_clock_spp_refused;
  _Atomic uint32_t a_tap_tempo_refusals; /* le_snapshot.tap_tempo_refusals */
  /* Control thread: accepted le_engine_set_clock_sync calls, and the source
   * the latest one asked for (the tempo setters refuse against it before the
   * callback has applied it). */
  uint32_t clock_sync_posted;
  int32_t clock_source_requested;

  /* The native MIDI input sink (#1228 Part 1; le_midi_port.h). Each port is
   * fed by the capture attached to it (le_engine_attach_midi_input) and
   * drained by the audio thread at block start (le_midi_ports_drain). The
   * bindings live in the ports themselves (a_owner), never in Dart. */
  le_midi_port midi_ports[LE_MAX_MIDI_PORTS];
  /* Audio-thread only: each port's lost flag and generation as of the last
   * drain, so a loss and a binding change are each dispatched once per edge
   * (a close followed at once by an attach moves the generation even though
   * the lost flag is already clear again). */
  int32_t midi_port_lost_seen[LE_MAX_MIDI_PORTS];
  uint32_t midi_port_gen_seen[LE_MAX_MIDI_PORTS];
  /* Published totals (le_snapshot.midi_in_*). */
  _Atomic uint32_t a_midi_in_rebinds;
  _Atomic uint32_t a_midi_in_events;
  _Atomic uint32_t a_midi_in_stale;
  _Atomic uint32_t a_midi_in_overflows;
  _Atomic uint32_t a_midi_in_lost;

  /* Clock send (#1228 Part 6). */
  le_clock_send clock_send;

  /* Quantized recording (control-thread-owned). When `quantize` is set, a record
   * press over an existing master arms `armed[ch]` (and does the one-time prep
   * an immediate record would) instead of acting now; the audio thread fires it
   * at the next loop top. Arming creates no undo layer (layers are captured
   * per pass on the audio thread), so cancelling is a plain disarm. */
  _Atomic int32_t a_record_timing_default;
  _Atomic int32_t a_record_timing_track[LE_MAX_TRACKS];
  _Atomic uint32_t a_record_timing_revision;
  _Atomic int32_t a_record_timing_result;
  uint32_t record_timing_posted_revision; /* sole control producer */
  uint64_t record_timing_command; /* existing end-of-block publication fence */
  uint32_t record_timing_publish_revision; /* callback: even revision at tail */
  int record_timing_publish_pending;
  le_record_timing_readback record_timing_cache;
  int armed[LE_MAX_TRACKS];
  /* What each arm is waiting for: 0 = loop top (quantize), 1 = input level
   * (auto-record), 3 = the Song/Band handoff. Lets toggling one feature
   * cancel only its own arms. */
  int armed_trigger[LE_MAX_TRACKS];

  /* When `rec_dub` is set, finalizing a recording with a record (second) press
   * continues into overdub instead of playback (the second-press "rec/dub"
   * mode), except on a take whose length is set (le_press_end_state). A stop still
   * ends in playback/stopped. Independently of this flag, a
   * track recorded over an existing master that auto-finishes (reaches its loop
   * length with no press) always continues into overdub, so layering stays live
   * rather than auto-stopping to playback the moment the loop completes.
   * Control-thread default, read on the audio thread via the finalize
   * end-state. */
  int rec_dub;
  /* SEG-226: a free first take's close snaps to its own beat. Control-
   * thread default, read on the audio thread at the press. */
  _Atomic int32_t a_take_snap;
  /* What the Undo of a snapped close needs, one close at a time: Free and
   * Song may close a second take before control filed the first, whose Undo
   * entry is then dropped. snap_head holds, per lane, the clean
   * head and both heard planes' heads as they were before the seam fold:
   * plane (l * 3 + p) at snap_head + (l * 3 + p) * snap_head_cap, where
   * snap_head_cap is the seam (sample rate / 100). Prefaulted at configure;
   * the callback writes it. */
  float* snap_head;
  int32_t snap_head_cap;
  /* Audio thread: the fold being saved (snap_save_ch -1 for none), its
   * frames, the lanes whose heard heads were saved, and whether a snapped
   * close waits to be published at the next block start, once the heard
   * post-pass has folded its images. */
  int32_t snap_save_ch, snap_save_len, snap_save_n;
  uint32_t snap_save_heard;
  int snap_rec_ready;
  /* Published at a block start, then a_snap_rec_seq is raised (release):
   * the track, the press's length P, the snapped length G, the head frames
   * saved, the live slot, the lanes with heard heads, and the track's
   * a_audio_rev then. Control files the Undo entry while that revision and
   * slot stand (le_take_snap_collect); snap_rec_seen is its last seq. */
  int32_t snap_rec_ch, snap_rec_press, snap_rec_len, snap_rec_n, snap_rec_slot;
  uint32_t snap_rec_heard, snap_rec_rev;
  _Atomic uint32_t a_snap_rec_seq;
  /* Ahead of a_snap_rec_seq while the callback writes any of the above. */
  _Atomic uint32_t a_snap_rec_begin;
  uint32_t snap_rec_seen;

  /* Loop-viz bucketing (audio-thread-local): peaks accumulate within the
   * current loop bucket and publish when the playhead crosses into the next. */
  int32_t loop_viz_bucket;
  float loop_viz_accum;
  float track_viz_accum[LE_MAX_TRACKS];
  /* Per-track bucket cursor over its full recorded length in every mode.
   * -1 means no bucket accumulated yet; content removal resets the cursor,
   * accumulator and published shape. Stopped tracks retain their last shape. */
  int32_t track_viz_bucket[LE_MAX_TRACKS];
  /* #1936: the take in flight's shape, drawn into a_track_viz while a track
   * RECORDS (le_capture_viz_tap) and mapped onto the finished loop when the
   * take closes (le_capture_viz_settle). cap_viz_width is the frames each
   * bucket covers: the target's 512th toward a known end, else
   * LE_CAP_VIZ_WIDTH0, or the loop's 512th over a master, doubling as the
   * take outgrows the buckets. cap_viz_origin is where the take's first frame
   * draws, in frames from the first bucket: 0 for a defining take, its place
   * in the loop over a master (SEG-202).
   * cap_viz_seen is the captured frames already drawn, cap_viz_target the
   * target the take started with, cap_viz_on 1 while a take is drawn.
   * Audio thread only; a_cap_viz_filled publishes the buckets drawn so far
   * (le_track_snapshot.capture_viz_points). */
  int32_t cap_viz_on[LE_MAX_TRACKS];
  double cap_viz_width[LE_MAX_TRACKS];
  int32_t cap_viz_seen[LE_MAX_TRACKS];
  int32_t cap_viz_target[LE_MAX_TRACKS];
  int32_t cap_viz_origin[LE_MAX_TRACKS];
  _Atomic int32_t a_cap_viz_filled[LE_MAX_TRACKS];
  /* Audio-thread scratch: each track's read index for the frame most recently
   * mixed (seg_base + trk_pos — multiples, divisions and Free/Song clocks all
   * applied). Published to a_play_pos once per block; stale (held) for a track
   * the mixer skipped, which is what a stopped track should show anyway. */
  int32_t trk_play_pos[LE_MAX_TRACKS];
  /* The engine frame (mod 2^32) of this callback's first sample, and of the
   * frame being processed (#941): every live owner's FX clock
   * (le_fx_state::clock_src). The audio thread writes both; a control-thread
   * reset reads the frame atomically. */
  uint32_t fx_clock_base;
  _Atomic uint32_t a_fx_frame;
  /* The chains' musical time (le_fx_tempo), callback-owned: re-anchored by
   * le_fx_tempo_tick at the top of each frame. fx_tempo_set is 0 until the
   * first anchor, and fx_tempo_log asks the next tick to log the anchor it
   * runs on (a performance arm). */
  le_fx_tempo fx_tempo;
  int32_t fx_tempo_set;
  int32_t fx_tempo_log;
  /* The chords of the current block (engine_chords.h), which
   * le_fx_tempo_tick hands the chains; the ones the capture's log holds; and
   * the sources the chains asked for since the block started. A bounce
   * starts from a_fx_chords. */
  uint32_t fx_chords;
  uint32_t fx_chords_logged;
  _Atomic uint32_t a_fx_chords;
  _Atomic uint32_t a_chords_asked;

  /* Latency harness (audio-thread-local + published state). The measurement
   * captures the input-magnitude envelope into lat_buf for a fixed window after
   * emitting the pulse, then cross-correlates it with the pulse to find the
   * round-trip by its peak (robust to crosstalk/noise). */
  int lat_active;
  int32_t lat_settle_remaining; /* silent frames left before the burst */
  int32_t lat_emit_remaining;
  int32_t lat_out;        /* the output the burst plays on */
  int32_t lat_in;         /* the input it returns on, or the loopback input */
  float lat_amp;          /* burst amplitude */
  uint32_t lat_request;   /* the caller's id for the current measurement */
  uint32_t lat_losses;    /* a_device_losses when it started */
  float* lat_buf;      /* envelope capture (control-thread allocated) */
  int32_t lat_buf_cap; /* capacity in frames */
  int32_t lat_buf_pos; /* write head during a measurement */

  char device_name[256];

  /* Explicit context + resolved device ids, used when capturing from a detected
   * loopback device (use_loopback_capture) or when a device is pinned by id.
   * Owned and managed by the miniaudio backend (engine_miniaudio.c). */
  ma_context context;
  int context_initialised;
  ma_device_id capture_id;
  ma_device_id playback_id;
  /* 1 when capture_id holds a resolved (pinned/loopback) capture device, so the
   * portable core can compute the loopback-excluded input mask from that device
   * UID after open. */
  int capture_id_set;
  /* 1 when playback_id holds a resolved (pinned) playback device, so the core
   * can set that interface's routing after open (#1046). */
  int playback_id_set;

  /* ---- #900: the audio-memory bookkeeping. At the END of the struct on
   * purpose: le_engine, le_track and le_lane hold the callback's hot data,
   * and a field added in the middle moves every offset after it, which has
   * cost the mixer measurably before (#1374). Nothing here is touched by the
   * callback except rt_stack_ready, once per device start. ---- */

  /* Device-thread-owned once started: 0 until the device thread's first
   * callback has prefaulted its stack (le_rt_prefault_stack). Cleared by the
   * control thread before each device start, while the thread is idle. */
  int rt_stack_ready;
  /* The background prefaulter (engine_prefault.c); NULL until its first job. */
  struct le_prefaulter* prefaulter;
  /* #1936: the beat analysis of a free first take (engine_analysis.h),
   * made by le_engine_configure; NULL when it could not be. The audio thread
   * owns the rest: ana_on while it feeds a defining take (track ana_track)
   * to the analysis, ana_wait while a closed take's answer is awaited,
   * counting ana_wait_frames against a second, for the loop of
   * ana_wait_len frames. a_tempo_settling publishes ana_wait. */
  struct le_analysis* analysis;
  /* SEG-85: the chords the Harmonizer sings on, made by le_engine_configure;
   * NULL when they could not be. */
  struct le_chords* chords;
  int32_t ana_on;
  int32_t ana_track;
  int32_t ana_wait;
  int32_t ana_wait_len;
  int32_t ana_wait_frames;
  _Atomic int32_t a_tempo_settling;
  _Atomic int32_t a_ana_track; /* ana_track while ana_on, else -1 */
  /* Buffers the callback may still name, waiting to be freed until the block
   * ticket of each is over (le_retire_buffer). The newest, and from there on by
   * le_rt_note_of. */
  float* retired;
  int32_t retired_count;
  /* lane_growth_command as of the last pass that freed removed lanes'
   * buffers (le_release_removed_lanes). */
  uint64_t lanes_released_at;
  /* Capture recency for the standby budget (le_keep_standbys): the counter,
   * and its value when a capture last started on each track (0: never). */
  uint64_t capture_seq_next;
  uint64_t capture_seq[LE_MAX_TRACKS];
  /* Per-lane spares, control-thread-owned (engine_commands.c):
   *   - standby: a loop-length shadow kept faulted in by the prefaulter while
   *     the track holds a take, so the shadow a punch-in arms at once is never
   *     faulted in on the press; a_standby_ready is set by the prefaulter when
   *     the whole buffer is in. Never seen by the callback until installed.
   *   - zero_spare: an untouched cap-sized mapping (zeros, no page behind it)
   *     kept on an EMPTY track's active lanes, so a take that needs a zeroed
   *     live slot swaps it in on the press instead of mapping one there. */
  le_lane_spares spares[LE_MAX_TRACKS][LE_MAX_LANES];
  /* Audio thread: each track's segment base, position in the segment and
   * segment length at the first frame of the block (mix_tracks_frame), for
   * every track, playing or not. */
  int32_t trk_clock_base[LE_MAX_TRACKS];
  int32_t trk_clock_pos[LE_MAX_TRACKS];
  int32_t trk_clock_len[LE_MAX_TRACKS];
  /* Published from them at block end: where each track plays, or restarts
   * from when stopped (a_clock_at: segment base plus position), and its
   * segment length (a_clock_seg). The control thread maps the coming second
   * of play positions to where an overdub writes them with the mixer's own
   * le_dub_write_index to fault a punch-in's shadow in (le_prefault_shadow). */
  _Atomic int32_t a_clock_at[LE_MAX_TRACKS];
  _Atomic int32_t a_clock_seg[LE_MAX_TRACKS];
  /* Audibility fades (#1400), audio-thread-owned (mix_tracks_frame). Each
   * gain moves one od_step per frame toward its gate (le_gate_step,
   * engine_fade.h), so a mute, an unmute, a solo, a Stop or a Play never
   * steps the output. At the end of the struct so no field the mixer already
   * reads moves (the arm64 64-lane mixer gate).
   *   - lane_mute_gain: toward 1 while the lane is unmuted.
   *   - trk_solo_gain: toward 1 while no other track's solo silences it.
   *   - trk_play_gain: the playing read's gain, toward 1 while the track
   *     plays (PLAYING or OVERDUBBING) and 0 when it stops.
   *   - trk_tail_gain: a Stop hands the playing read's gain to the tail,
   *     which reads on from where the track stopped (trk_tail_index) and
   *     fades to 0. A Play during that fade fades the new read in over it,
   *     so the two cross rather than jump.
   *   - trk_head_index: the index the playing read read on its last frame.
   *   - trk_gate_stale: the mixer skipped the track as idle, so its lane and
   *     solo gains did not move; they are set to their gates on the next
   *     frame it is mixed. 1 at create. */
  float lane_mute_gain[LE_MAX_TRACKS][LE_MAX_LANES];
  float trk_solo_gain[LE_MAX_TRACKS];
  float trk_play_gain[LE_MAX_TRACKS];
  float trk_tail_gain[LE_MAX_TRACKS];
  double trk_head_index[LE_MAX_TRACKS];
  double trk_tail_index[LE_MAX_TRACKS];
  uint8_t trk_gate_stale[LE_MAX_TRACKS];
  /* The lane count each track was mixed with last frame: a lane added since
   * starts at its gate. */
  uint8_t trk_lane_n[LE_MAX_TRACKS];

  /* Per-buffer FX snapshot scratch, audio-thread-owned (slice 3f).
   *
   * Written and read only inside one callback, so it carries no state across
   * buffers and needs no atomics — but it lives HERE rather than on the
   * callback's stack because it is sized by LE_FX_MAX, and an audio thread's
   * stack is the one budget in this engine that is neither ours to set nor
   * reported by the host. At the eight-slot ceiling these arrays were 32 KB
   * of frame; the accepted FX design needs a chain long enough to hold
   * several racks, and on the stack that number buys itself in kilobytes of
   * a budget nothing measures. In the engine struct it is one allocation
   * made during engine construction, outside the audio callback.
   *
   * At the end of the struct since the parameter width went to 32 (#887 part
   * 4): about a megabyte now, and where it stood it moved every offset after
   * it, the tracks included. */
  le_fx_snapshot fx_snap;
  /* Every chain owner's published parameters (float bits, 0..1), one row
   * per owner; each owner's a_fx_param points at its row (le_engine_create).
   * Rows: the lanes (track * LE_MAX_LANES + lane), then the track buses, the
   * monitors, the output buses and the All tracks config. */
  _Atomic uint32_t fx_param_store[LE_FX_PARAM_OWNERS][LE_FX_MAX][LE_FX_PARAMS];
  /* Per slot of the same owners, by the same rows (each owner's fx_meta). */
  le_fx_slot_meta fx_slot_meta[LE_FX_PARAM_OWNERS][LE_FX_MAX];
  /* The Song and Band handoff's kind and Band edge latch (#1323), documented
   * with song_source above. Appended here, after the mixer's state, so they
   * move no offset the callback reads every frame. */
  int song_record, song_edge;
  /* Effects on more than one core (#1515), at the end so they move no offset
   * the callback reads every frame. fx_par is what a block's jobs share;
   * obus_time the output buses' clock and tempo in the second loop
   * (le_fx_time); fx_pool the worker threads (engine_workers.c, control
   * thread only). fx_workers_req and fx_cores are the request
   * (le_engine_set_fx_workers): the workers and the cores, the callback's
   * first, -1 for none. */
  le_fx_par fx_par;
  le_fx_time obus_time;
  le_fx_worker_tm fx_worker_tm[LE_FX_WORKERS_MAX];
  le_fx_round_tm fx_round_tm;
  struct le_fx_pool* fx_pool;
  _Atomic int32_t fx_workers_req; /* read by any thread's telemetry pull */
  int32_t fx_cores[1 + LE_FX_WORKERS_MAX];
  /* The pitch bridge per track (#1675, engine_bridge.h), at the end so the
   * mixer's hot track state keeps its layout; le_track_bridge_of. */
  le_track_bridge bridges[LE_MAX_TRACKS];
  int32_t bridge_hop; /* le_bridge_hop of the rate, set per buffer */
  /* Whether any track bridges this buffer: its `on`, or a turn window still
   * mixing whose old head was bridged. Set by le_transpose_select, the only
   * place `on` becomes 1, and read once a buffer: 0 keeps the mixer on its
   * plain read, with the bridge's state neither loaded nor stored. */
  int32_t bridge_any;
  /* The heard image (#1713, engine_heard.c), at the end so no field the
   * mixer already reads moves. heard: per lane, see le_heard. heard_log:
   * per track, the block's records (callback-owned). heard_i: the callback
   * frame the heard mixer last mixed in a sub-block's first frame loop
   * (mix_tracks_frame_heard sets it), -1 outside that loop, which is how a
   * content operation knows to log itself rather than run (le_heard_op).
   * Steps a frame runs before its mixer (the input, a sound-activated
   * start) see the previous frame's value, or -1 on a sub-block's first
   * frame: only content operations come from there, and their order in the
   * log, not their frame, is what the post-pass replays; a write record
   * must come from the mixer.
   * heard_trk: tracks with a lane that holds an image, by block (callback).
   * heard_inputs: the inputs a capturing heard lane records, by block, whose
   * chains run whether or not they are monitored. */
  le_heard heard[LE_MAX_TRACKS][LE_MAX_LANES];
  le_heard_log heard_log[LE_MAX_TRACKS];
  int32_t heard_i;
  uint32_t heard_trk;
  uint32_t heard_lanes[LE_MAX_TRACKS];
  uint64_t heard_inputs;
  /* Callback: the frame a pass whose layer holds heard images retired at,
   * its retire announced after the block's post-pass (le_dub_boundary), and
   * the slot and generation it retired as, which a later step of the same
   * block may clear from the track (a deferred fresh start). */
  uint64_t heard_retire_frame[LE_MAX_TRACKS];
  int32_t heard_retire_slot[LE_MAX_TRACKS];
  uint32_t heard_retire_gen[LE_MAX_TRACKS];
  int32_t heard_retire_len[LE_MAX_TRACKS];
  uint32_t heard_retire_mask;
  /* Control: le_record_impl's verdict that the fresh take it prepares zeroes
   * its live slots, for le_post_record_image. */
  int heard_zero;
  /* Callback: inputs whose chain runs as a job this block, kept every
   * block, heard or not, so the next one knows which ran (le_heard_block_begin),
   * and each lane's input as the block started. */
  uint64_t heard_jobs;
  int32_t heard_input[LE_MAX_TRACKS][LE_MAX_LANES];
  /* Dropped records over the engine's life (le_heard_log), for tests. */
  _Atomic uint32_t a_heard_dropped;
  /* Sync and Band takes whose part past the kept length was dropped because
   * no layer could be had for it (SEG-276). */
  _Atomic uint32_t a_take_extra_dropped;
  /* Lanes holding an image in any slot (le_heard.a_slots > 0), so a block
   * where none does skips le_heard_block_begin's walk. */
  _Atomic int32_t a_heard_lanes;
  /* The rendered tails (part 3, see le_heard_ring): each input's recent
   * chain input; each track's pass (callback); the tail the callback adds
   * into a track's image (published by control, cleared by the callback
   * when it is done with it); control's tail in flight per track; and the
   * hand-off to the cache worker (set by control, taken by the worker). */
  le_heard_ring heard_ring[LE_MAX_MONITORED_INPUTS];
  le_heard_pass heard_pass[LE_MAX_TRACKS];
  le_heard_end heard_end[LE_MAX_TRACKS];
  struct le_heard_tail* _Atomic heard_tail[LE_MAX_TRACKS];
  struct le_heard_tail* heard_tail_ctl[LE_MAX_TRACKS];
  /* Control: a newer pass end's tail, built at once (its input window is
   * copied before the ring moves on) while the older one is still in flight
   * and queued once that one is freed. */
  struct le_heard_tail* heard_tail_next[LE_MAX_TRACKS];
  struct le_heard_tail* _Atomic heard_tail_queue[LE_MAX_TRACKS];
  /* #1741: what a take records of each input's chain is its Pre run; its
   * Post entries are the lane's, running live (slice 3e's rule: the print
   * is the Pre printer). heard_mon_pre: each input chain's Pre run, from its
   * recipe (the monitor's own processing ignores it). heard_tap_mask: the
   * inputs whose job notes the signal after that run this block, where a
   * capturing heard lane records a chain with Post entries (callback);
   * heard_tap_at the run's length for each, and heard_tap_l/r the signal,
   * written by the job, read by the post-pass. */
  _Atomic int32_t heard_mon_pre[LE_MAX_MONITORED_INPUTS];
  uint64_t heard_tap_mask;
  int32_t heard_tap_at[LE_MAX_MONITORED_INPUTS];
  float heard_tap_l[LE_MAX_MONITORED_INPUTS][LE_FX_BLOCK];
  float heard_tap_r[LE_MAX_MONITORED_INPUTS][LE_FX_BLOCK];
  /* Track chains as jobs (#1729, le_trk_job), at the end so no field the
   * mixer reads moves. trk_jobs_live: the tracks the block records, 0
   * outside a block whose track chains run as jobs (callback). trk_job_rec:
   * the block's frames the mixer has recorded so far. trk_job_tc: the
   * block's track count. at_time: the All tracks chains' clock and tempo
   * while their stage runs after the join. */
  le_trk_job trk_job[LE_MAX_TRACKS];
  /* The block's track jobs: job k of le_fx_par from trk_job_mon_n on runs
   * track trk_job_t[k - trk_job_mon_n]; the ones before are monitors. */
  int32_t trk_job_mon_n;
  uint64_t trk_job_mon_mask; /* the inputs those monitor jobs run */
  int32_t trk_job_t[LE_MAX_TRACKS];
  uint32_t trk_jobs_live;
  uint32_t trk_job_rec;
  int32_t trk_job_tc;
  int32_t trk_job_at_tev;
  le_fx_time at_time;
  /* Native tests only: the blocks whose track chains ran as jobs, counted by
   * le_trk_jobs_begin with or without callback telemetry (the workers' job
   * counts are telemetry). It lives here, not in a static, because the
   * callback writes it in every such block: a static's page is neither
   * prefaulted nor fork-shielded (rt_alloc.h), and its first write after a
   * fork faults on the audio thread unless another thread wrote the page
   * first. */
  uint64_t trk_job_blocks;
  /* Each captured input's raw recording (#1805): one mono ring per input
   * in perf.input_mask, the clean sample before its monitor chain, gate,
   * volume and pan, pushed every frame while armed (mix_monitors_frame).
   * Allocated, published and freed with perf.monitor_ring, under the same
   * rules (le_perf_capture), for the sources in perf_raw_mask (frozen at
   * arm, le_perf_capture_sets): every device input and active instrument,
   * monitored or not. Kept here at the end, outside `perf`, so no field the
   * mixer reads moves. */
  le_audio_ring perf_raw_ring[LE_MAX_MONITORED_INPUTS];
  uint64_t perf_raw_mask;
  /* The live input through a track's chain (SEG-125), at the end so no field
   * the mixer reads moves. a_mon_done[c]: input c's job of the block has run
   * (le_fx_monitor_job), which a live track's job waits for. */
  le_live live;
  _Atomic uint32_t a_mon_done[LE_MAX_MONITORED_INPUTS];
  /* Track start and Track stop (SEG-201, engine_track_wait.inc), at the end
   * so no field the mixer reads moves. waits has a bit for each track with a
   * wait and one for stop_all, start_waits for the tracks whose Play waits:
   * the shared clock runs on to the top for them. Callback-owned but for
   * a_wait. */
  uint32_t waits, start_waits;
  uint32_t stops_landed; /* stopped on their own since le_stops_settle */
  le_stop_all stop_all;
  le_track_wait wait[LE_MAX_TRACKS];
  /* Four chunk maps (LE_DUB_CHUNK) per track in one block, allocated for the
   * longest loop at configure and cleared by the callback as it takes one into
   * use. Two belong to the undo layers in flight, and each track points to
   * them (le_track.dub_map, dub_retire_map). fold_map holds the chunks of the
   * running Sync fold that were finished ahead of its walk, because a dub was
   * about to write there (le_fold_chunk), and held_fold_map the same of the
   * fold control finishes (le_track.held_fold). At the end so no field the
   * mixer reads moves. */
  _Atomic uint32_t* chunk_maps;
  _Atomic uint32_t* fold_map[LE_MAX_TRACKS];
  _Atomic uint32_t* held_fold_map[LE_MAX_TRACKS];
  /* Images kept at the rate they were recorded at (SEG-288,
   * engine_own_rate.h), at the end so no field the mixer reads moves.
   * own[t][slot]: what slot [slot] of track t's pool has of such an image, NULL
   * for a slot like any other; control publishes it (release), the callback
   * loads it per frame.
   * a_own_images: how many slots in the engine have one. The callback reads it
   * as a block starts and mixes the block with a copy that reads them while
   * there are any: an Undo inside the block may make any of them live, but a
   * new one waits for a command, so for a later block. An undo layer counts
   * once it is filed, before the live slot it was copied from lets go of the
   * image (le_own_settle), so the count is never 0 between the two.
   * own_rows: LE_OWN_ROWS coefficient rows per track, the callback's, made
   * with the first image. The rest is control's: how many slots of a track
   * have an image, the coefficient tables, what was dropped and is not freed
   * yet, and the last id given. */
  struct le_own_slot* _Atomic own[LE_MAX_TRACKS][LE_POOL_SLOTS];
  _Atomic int32_t a_own_images;
  struct le_own_row* own_rows;
  int32_t own_count[LE_MAX_TRACKS];
  struct le_rate_table* rate_tables;
  struct le_own_slot* own_retired;
  uint32_t own_next_id;
  struct le_own_copier* _Atomic own_copier; /* engine_own_copy.c */
  struct le_own_ahead* _Atomic own_ahead;   /* engine_own_ahead.c */
  /* When a pool slot may be freed (SEG-300, le_block_over in engine_core.h),
   * at the end so no field the mixer reads moves. Control raises a_block_ticket
   * when it takes a slot from the callback. A block reads it as it begins and
   * stores what it read in a_block_ticket_done as it ends, so once that reaches
   * a ticket, every block that may have begun with the slot is over. */
  _Atomic uint64_t a_block_ticket;
  _Atomic uint64_t a_block_ticket_done;
  /* Control only from here on (engine_memory.h). The ticket of the last time
   * the slot was taken from the callback, 0 for never. */
  uint64_t slot_ticket[LE_MAX_TRACKS][LE_POOL_SLOTS];
  uint64_t empty_ticket[LE_MAX_TRACKS]; /* seen EMPTY, no take waiting; 0: not */
  int empty_clean[LE_MAX_TRACKS]; /* its own buffer was replaced since */
  int32_t opened_seq;     /* the newest step a session brought (le_hist_entry) */
  uint64_t mem_looked_at; /* a_frames at the last le_mem_look */
  int32_t mem_copying;    /* le_mem_ask_copy runs for this track + 1, or 0 */
  uint32_t mem_plans;     /* le_mem_plan.id of the last plan */
  uint64_t steps_dropped; /* for the tests and bench_memory_full */
  /* How long the take on each track can get (engine_take.h). a_take_cap: the
   * frames it may play, from control. a_take_start: its record_start, from the
   * callback. */
  _Atomic int32_t a_take_cap[LE_MAX_TRACKS];
  _Atomic int32_t a_take_start[LE_MAX_TRACKS];
  le_take_claim takes[LE_MAX_TRACKS]; /* control only */
  /* The images a save is reading (engine_hold.h). */
  struct le_hold* holds;
  int32_t hold_cap;
  int32_t hold_live; /* entries in use */
  int32_t hold_next; /* the last id given out */
};

/* Points every chain owner at its rows of fx_param_store and fx_slot_meta, in
 * the order LE_FX_PARAM_OWNERS documents. Fixed for the engine's life:
 * le_engine_create calls it once, before anything can run (as do the tests
 * that build an engine by hand). */
static inline void le_engine_bind_fx_rows(le_engine* e) {
  int32_t row = 0;
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
      e->tracks[t].lanes[l].fx_meta = e->fx_slot_meta[row];
      e->tracks[t].lanes[l].a_fx_param = e->fx_param_store[row++];
    }
  }
  for (int32_t t = 0; t < LE_MAX_TRACKS; ++t) {
    e->tracks[t].bus.fx_meta = e->fx_slot_meta[row];
    e->tracks[t].bus.a_fx_param = e->fx_param_store[row++];
  }
  for (int32_t c = 0; c < LE_MAX_MONITORED_INPUTS; ++c) {
    e->monitors[c].fx_meta = e->fx_slot_meta[row];
    e->monitors[c].a_fx_param = e->fx_param_store[row++];
  }
  for (int32_t k = 0; k < LE_MAX_OUTPUT_BUSES; ++k) {
    e->outputs[k].fx.fx_meta = e->fx_slot_meta[row];
    e->outputs[k].fx.a_fx_param = e->fx_param_store[row++];
  }
  e->all_tracks.fx_meta = e->fx_slot_meta[row];
  e->all_tracks.a_fx_param = e->fx_param_store[row++];
}

/* Fills `out` (room for `max`) with the host's playback or capture devices and
 * writes the count into *count. Uses a transient context so it never disturbs a
 * running device. `capture` selects the direction. Defined in engine.c;
 * declared here because the Linux JACK pin hook resolves friendly device names
 * through it (le_jack_device_name). */
int32_t enumerate_devices(le_device_info* out, int32_t max, int32_t* count,
                          int capture);

/* Opens a TRANSIENT probe context — the throwaway ma_context enumeration and
 * loopback detection run on, never the streaming one — honouring the platform's
 * probe-backend seam (le_platform_probe_backends).
 *
 * Why probes need their own answer: ma_context_init(NULL, 0, ...) walks
 * miniaudio's default backend list in enum order, and on Linux that puts
 * ma_backend_pulseaudio BEFORE ma_backend_alsa. On the appliance
 * (SEGNO_ALSA_ONLY, no PulseAudio server in the image) every probe therefore
 * attempted a Pulse connection that could only fail, once per poll — and each
 * failed attempt leaked a memfd (#721). Everywhere else the seam returns
 * (NULL, 0) and this is exactly the call the probe sites made before.
 *
 * Returns MA_SUCCESS with *ctx open (caller owns ma_context_uninit), or the
 * miniaudio error on failure. Defined in engine_devices.c. */
ma_result le_probe_context_init(ma_context* ctx);

/* Device-resolution helpers defined in the portable core (engine.c) and shared
 * with the miniaudio backend (engine_miniaudio.c), which resolves pinned /
 * loopback device ids at device open. le_find_loopback also backs the FFI
 * le_detect_loopback. Both operate on an already-open ma_context. */
void le_find_loopback(ma_context* ctx, le_loopback_info* out,
                      ma_device_id* out_id);
int le_resolve_device_id(ma_context* ctx, int capture, const char* want,
                         ma_device_id* out_id);

/* Relaxed atomic accessors for the published int32 snapshot fields. `static
 * inline` so every TU that touches engine state (the core and the per-OS seam
 * bodies) gets its own copy with no external symbol — no double-definition
 * risk. */
static inline int32_t load_i32(_Atomic int32_t* slot) {
  return atomic_load_explicit(slot, memory_order_relaxed);
}
static inline void store_i32(_Atomic int32_t* slot, int32_t v) {
  atomic_store_explicit(slot, v, memory_order_relaxed);
}

/* Lane [ln]'s live slot, for a callback that goes on to read the slot itself
 * while an Undo may publish one: a slot kept at a rate of its own is given its
 * buffers just before that (le_own_open, SEG-288). */
static inline int32_t le_live_slot(const le_lane* ln) {
  return atomic_load_explicit(&((le_lane*)ln)->a_live, memory_order_acquire);
}

/* A take's as-played anchor (#854): the master lap, counted from the rig's
 * lap 0 and reduced modulo the take's multiple, that the take's first lap
 * plays on. A track of multiple k reads segment (loop_iteration - start_iter)
 * mod k, so the anchor is start_iter's residue. start_iter only ever holds a
 * lap count or a small negative lap (le_track_anchor_set, a length edit's
 * segment rebase), so its signed value is the true one. 0 for a take of one
 * base loop and for a Sync division. */
static inline int32_t le_track_anchor(le_track* t) {
  const int32_t k = load_i32(&t->a_multiple);
  if (k <= 1) return 0;
  const int64_t a = (int64_t)t->start_iter % k;
  return (int32_t)(a < 0 ? a + k : a);
}

/* Places a take at `anchor` (#854): start_iter becomes the anchor's residue
 * at or below lap 0, so loop_iteration - start_iter is a lap count that is
 * never negative, from the 0 a reset restarts at as much as from a running
 * lap. Reads the multiple, so call after it is set. Publishes the anchor at
 * once: control files it on an undo to empty, which may land before the
 * block's end publishes it. */
static inline void le_track_anchor_set(le_track* t, int32_t anchor) {
  const int32_t k = load_i32(&t->a_multiple);
  const int32_t a = k > 1 && anchor > 0 ? anchor % k : 0;
  t->start_iter = a > 0 ? (uint64_t)0 - (uint64_t)(k - a) : 0;
  store_i32(&t->a_anchor, a);
}

/* A restart keeps every take on its anchor (#854): start_iter moves to the
 * same residue at or below lap 0. */
static inline void le_track_anchor_rebase(le_track* t) {
  le_track_anchor_set(t, le_track_anchor(t));
}

/* Bumps a track's content revision (FX v3 part 2, [R1]) — call at every row of
 * the a_audio_rev bump-site table (see its declaration). `static inline` here
 * because BOTH threads bump (audio: finalize/dub sites in engine_process.c;
 * control: undo/redo/clear/import sites in engine_commands.c /
 * engine_session.c). Release orders the content mutation that PRECEDES a bump
 * before it for an acquire reader; it deliberately does NOT order writes that
 * FOLLOW an audio-side bump (overdub entry bumps before the pass's in-place
 * writes, and adds a fence of its own for a copy that is checked only once) —
 * for that window the LOAD-BEARING guard is the wet cache's collect-time
 * re-check [B5] (engine_cache.c le_cache_collect): a render is published only
 * if the revision still equals the enqueue-time read, so a copy torn by
 * post-bump writes is discarded, never published. The enqueue copy's own
 * seqlock-style re-read narrows the same window earlier as a
 * cheap first line of defence. */
static inline void le_audio_rev_bump(le_track* t) {
  const uint32_t rev =
      atomic_fetch_add_explicit(&t->a_audio_rev, 1u, memory_order_release) +
      1u;
  atomic_store_explicit(&t->a_src_key, rev, memory_order_release);
}

/* Bumps the revision for a change that leaves the live slot's PCM as it is
 * and gives the content its key [key] back; 0 names it afresh (a_src_key). */
static inline void le_audio_rev_bump_keyed(le_track* t, uint32_t key) {
  le_audio_rev_bump(t);
  if (key != 0u) atomic_store_explicit(&t->a_src_key, key, memory_order_release);
}

/* Bumps the revision for the live take's own ending: the PCM changes, so its
 * renders are stale and it gets a new key, but it is still the same take, and
 * the key it had is kept beside the new one (finished). Audio thread. The
 * control thread may have swapped another image live meanwhile; then the
 * exchange fails, or it stores that image's key over this one. */
static inline void le_audio_rev_bump_finished(le_track* t) {
  uint32_t was = atomic_load_explicit(&t->a_src_key, memory_order_acquire);
  const uint32_t rev =
      atomic_fetch_add_explicit(&t->a_audio_rev, 1u, memory_order_release) +
      1u;
  const uint32_t i = t->finished_next++ % LE_POOL_SLOTS;
  atomic_store_explicit(&t->finished[i].a_key, 0u, memory_order_release);
  atomic_store_explicit(&t->finished[i].a_was, was, memory_order_release);
  atomic_store_explicit(&t->finished[i].a_key, rev, memory_order_release);
  (void)atomic_compare_exchange_strong_explicit(
      &t->a_src_key, &was, rev, memory_order_acq_rel, memory_order_relaxed);
}

/* The key image [key] had before its own endings were added (finished). */
static inline uint32_t le_track_unfinished_key(le_track* t, uint32_t key) {
  for (int32_t i = 0; i < LE_POOL_SLOTS; ++i) {
    if (atomic_load_explicit(&t->finished[i].a_key, memory_order_acquire) !=
        key) {
      continue;
    }
    const uint32_t was =
        atomic_load_explicit(&t->finished[i].a_was, memory_order_acquire);
    if (was == 0u ||
        atomic_load_explicit(&t->finished[i].a_key, memory_order_acquire) !=
            key) {
      return key;
    }
    key = was;
    i = -1; /* a tail after a seam fold: keys only go back, so this ends */
  }
  return key;
}

/* The key of a take that has settled, or 0 while anything still writes it. An
 * EMPTY track keeps the take it was emptied of in its live slot, and nothing
 * writes that one: however often Clear is pressed, it keeps the key by which it
 * comes back and by which a save still reads it (engine_hold.h). */
static inline uint32_t le_track_settled_key(le_track* t) {
  const int32_t st = load_i32(&t->a_state);
  if (st != LE_TRACK_EMPTY &&
      ((st != LE_TRACK_PLAYING && st != LE_TRACK_STOPPED) ||
       load_i32(&t->a_layer_in_flight) || t->seam_capture > 0 ||
       t->xfade_capture > 0)) {
    return 0u;
  }
  return atomic_load_explicit(&t->a_src_key, memory_order_acquire);
}

/* Files the key of the content a finished pass backed up on its shadow [s]
 * (#1179, a_src_key): the first pass of a session holds the pre-session
 * content, whose key is known; a later pass holds content that never sounded
 * settled, so its slot is given none and comes back live under a fresh key. */
static inline void le_file_pass_key(le_track* t, int32_t s) {
  if (s < 0 || s >= LE_POOL_SLOTS) return;
  atomic_store_explicit(&t->a_slot_key[s], t->pass_key, memory_order_relaxed);
  t->pass_key = 0;
  /* ...and whether that content used the tempo (SEG-278). */
  store_i32(&t->a_slot_timed[s], t->pass_timed);
}

/* Whether anything has been written that the armed layer backs up. A take's
 * part past its length counts, which the fold lays down (dub_fold). */
static inline int le_dub_written(const le_track* t) {
  return t->dub_slot >= 0 && (t->dub_held > 0 || t->dub_fold > 0);
}

/* Whether the layer on its way out holds the whole loop. */
static inline int le_dub_whole(const le_track* t) {
  return t->dub_retire_slot >= 0 &&
         t->dub_retire_at >= le_dub_chunks(t->dub_len);
}

/* Forgets every slot's content key (session import: the slots are refilled
 * with PCM no key names). */
static inline void le_track_forget_slot_keys(le_track* t) {
  for (int s = 0; s < LE_POOL_SLOTS; ++s) {
    atomic_store_explicit(&t->a_slot_key[s], 0u, memory_order_relaxed);
  }
}

/* Track [ch]'s effective forced loop multiple: its per-track override, or the
 * global default when it inherits (target 0). 0 means auto (round up on stop).
 * `static inline` here because BOTH threads decide from it — the audio thread's
 * finalize_new_track fixes the length with it, and the control thread's
 * first-wrap pre-arm gate (le_capture_may_overdub) predicts that same finalize
 * — and the two must never diverge. */
/* Whether track [t] follows the tempo, from the published fields. */
static inline int le_track_follows_published(le_engine* e, le_track* t) {
  const int32_t own = atomic_load_explicit(&t->a_follow_override,
                                           memory_order_relaxed);
  return own >= 0
             ? own
             : atomic_load_explicit(&e->a_follow_tempo, memory_order_relaxed);
}

/* The span track [t]'s take plays over (#1179 Part 4a): its own length,
 * unless it follows the tempo on a clock a retime moved since the take was
 * laid down, then that length scaled by the clock. From the published
 * fields, so the callback, the cache scheduler and the snapshot agree. */
static inline int32_t le_track_play_span(le_engine* e, le_track* t) {
  const int32_t len = atomic_load_explicit(&t->lanes[0].a_len,
                                           memory_order_relaxed);
  const int32_t clock = atomic_load_explicit(&e->a_master_len,
                                             memory_order_relaxed);
  const int32_t span = atomic_load_explicit(&t->a_span_clock,
                                            memory_order_relaxed);
  if (len <= 0 || clock <= 0 || span <= 0 || span == clock ||
      !le_track_follows_published(e, t)) {
    return len;
  }
  const int64_t play = (int64_t)len * clock / span;
  return play > 0 && play <= INT32_MAX ? (int32_t)play : len;
}

/* The render length track [t] wants (#1179 Part 4a-ii): its span when it
 * plays over another span with Pitch Unchanged (a stretch render keeps the
 * pitch), else its own length (no stretch). A span within the tolerance of
 * the take wants no stretch (4a-ii M1): the head absorbs the residual, so a
 * small tempo move keeps a transposed track on its plain render and an
 * untransposed one on its dry take, with no new render. */
/* Track t's pitch bridge (#1675). */
static inline le_track_bridge* le_track_bridge_of(le_engine* e,
                                                  const le_track* t) {
  return &e->bridges[t - e->tracks];
}

static inline int32_t le_track_want_out(le_engine* e, le_track* t) {
  const int32_t len = atomic_load_explicit(&t->lanes[0].a_len,
                                           memory_order_relaxed);
  const int32_t play = le_track_play_span(e, t);
  if (play == len || le_src_len_within(len, play)) return len;
  const int32_t own = atomic_load_explicit(&t->a_pitch_override,
                                           memory_order_relaxed);
  const int follows_speed =
      own >= 0 ? own
               : atomic_load_explicit(&e->a_pitch_follows,
                                      memory_order_relaxed);
  return follows_speed ? len : play;
}

/* How track [t]'s notes are to be moved now (SEG-306): all zero to play it as
 * recorded, which it does with Quantize off or bypassed, in Free and Song,
 * where a track runs on its own length, and without a beat grid. The grid is
 * the one of the clock the take was laid down against, so a retime moves no
 * line. From the published fields, for the callback and control alike. */
static inline le_loop_quant le_track_want_quant(le_engine* e, le_track* t) {
  const le_loop_quant none = {0};
  const int32_t own = load_i32(&t->a_loop_quantize);
  const int32_t set = own >= 0 ? own : load_i32(&e->a_loop_quantize);
  const int32_t mode = load_i32(&e->a_looper_mode);
  const int32_t laid = load_i32(&t->a_span_clock);
  const le_loop_quant q = {set,
                           load_i32(&e->a_loop_beats),
                           laid > 0 ? laid : load_i32(&e->a_master_len),
                           load_i32(&e->a_ts_num),
                           load_i32(&e->a_ts_den),
                           load_i32(&t->a_one_shot) != 0};
  if (le_loop_quant_note(set) == LE_QUANTIZE_OFF ||
      le_loop_quant_percent(set) == 0 ||
      load_i32(&e->a_loop_quantize_bypass) ||
      mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG ||
      q.beats <= 0 || q.span <= 0 || q.ts_num <= 0 || q.ts_den <= 0 ||
      load_i32(&t->lanes[0].a_len) <= 0) {
    return none;
  }
  return q;
}

/* The fixed multiple a later take records to, 0 for Auto. In Multi every
 * track is one master loop long (song-mode-spec.md: "locked to the same
 * length"), so every later take records as an explicit ×1: it finishes by
 * itself after one loop and its write head wraps at the loop. Every other
 * mode records Auto: Sync and Band choose the length when the take ends,
 * Free and Song keep what was played (SEG-200; the Looper X has no
 * per-track multiple). Shared by the audio thread and the control
 * thread's pre-arm gate. */
static inline int32_t le_effective_multiple(const le_engine* e) {
  const int32_t mode = atomic_load_explicit(
      (_Atomic int32_t*)&e->a_looper_mode, memory_order_relaxed);
  return mode == LE_LOOPER_MODE_MULTI ? 1 : 0;
}

/* Sync/Band quantize gate (B3, D16/D18): whether channel [ch]'s finalize
 * should snap to the nearest valid multiple-or-division of the PRIMARY
 * track's length instead of the ordinary auto-round-up / forced-multiple
 * rule (le_effective_multiple, above — bypassed entirely when this is true,
 * per the manual's "every later track is AUTO", song-mode-spec.md §1).
 * `static inline` here for the same reason as le_effective_multiple: BOTH
 * threads decide from it and must never diverge — the control thread
 * (le_engine_record) uses it to decide whether a non-primary EMPTY track's
 * record press force-arms to the primary's loop top instead of starting
 * immediately, and the audio thread (finalize_new_track) uses it to decide
 * the actual ratio.
 *
 * True only when ALL of:
 *   - mode is SYNC or BAND;
 *   - a primary track is crowned (a_primary_track >= 0) and it is not [ch]
 *     itself (the primary's own recording never quantizes against itself —
 *     also correctly excludes the primary's OWN first-ever defining take,
 *     see the a_len check below);
 *   - the primary track already has content (lane 0's a_len > 0, read
 *     BEFORE finalize_new_track mutates anything for [ch] — so if [ch] IS
 *     the primary mid its own first recording, a_len still reads its
 *     pre-take value: 0 the very first time, correctly reading "not yet
 *     established" and falling back to ordinary Multi-style rounding, the
 *     documented D16 fallback);
 *   - the primary's own recorded length is EXACTLY one base loop
 *     (a_multiple == 1 AND a_sync_divisor == 0 — BOTH are required: a Sync
 *     DIVISION track also publishes a_multiple == 1 inertly alongside its
 *     nonzero divisor, so a_multiple alone cannot tell "one plain base
 *     loop" apart from "a fractional slice of some OTHER track" —
 *     adversarial-review BUG 3. Without the divisor check, crowning a
 *     division track as primary would make every downstream formula treat
 *     its fractional length as if it were a full base loop, corrupting
 *     the math for every dependent track. Checked here — the one gate both
 *     threads consult — rather than at crown time (the crown is a
 *     persistent designation, settable before content even exists; crowning
 *     a recorded track makes it one base loop, le_crown_apply), matching this file's existing
 *     "recompute live, don't trust the setter" discipline (see
 *     le_effective_multiple, le_looper_mode_switch_blocked). A track crowned while
 *     holding a divisor simply reads as "not yet established" — the same
 *     D16 fallback as no primary at all, so every OTHER track's
 *     recording degrades gracefully to ordinary Multi-style behavior
 *     rather than corrupting). This is what lets every formula below use
 *     e->clock.length directly as "the primary's length": if some OTHER
 *     track happened to record first and define e->clock (D16's fallback
 *     lets that happen), and the primary later records into that
 *     already-established master as a k != 1 multiple, e->clock.length no
 *     longer equals the primary's own length — a rare mis-ordering this
 *     conservatively falls back on rather than risk incoherent divide/
 *     multiply math (documented limitation, not a crash — and largely
 *     closed by finalize_new_track's le_is_reestablishing_primary path,
 *     engine_process.c, which now forces the primary's OWN recording to
 *     exactly one base loop whenever it lands here). */
static inline int le_sync_quantize_active(le_engine* e, int32_t ch) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode != LE_LOOPER_MODE_SYNC && mode != LE_LOOPER_MODE_BAND) return 0;
  const int32_t primary = load_i32(&e->a_primary_track);
  if (primary < 0 || primary >= e->track_count || primary == ch) return 0;
  le_track* pt = &e->tracks[primary];
  if (load_i32(&pt->lanes[0].a_len) <= 0) return 0;
  if (load_i32(&pt->a_sync_divisor) != 0) return 0;
  return load_i32(&pt->a_multiple) == 1;
}

/* Adversarial-review BUG 4 fix: whether channel [ch] IS the crowned primary
 * in Sync/Band mode — regardless of whether it is currently "established"
 * (le_sync_quantize_active deliberately excludes ch == primary from its
 * own gate). Used by finalize_new_track to force the primary's OWN
 * re-record to exactly one base loop instead of the ordinary auto-round-up
 * whenever it lands here (e->clock.length > 0 already — i.e. this is NOT
 * the primary's first-ever defining take, which goes through
 * finalize_master instead and is untouched by this).
 *
 * Concretely: clearing the primary while a dependent Sync track survives
 * keeps e->clock alive (handle_clear only resets it when EVERY track is
 * empty) — a_primary_track itself also survives, per D18. Re-recording the
 * primary then hits finalize_new_track (e->clock.length is nonzero), and
 * without this check it would auto-round like any other track — landing
 * a_multiple at 2 or 4 if the new take doesn't match the old base exactly,
 * silently "un-establishing" the primary (le_sync_quantize_active's
 * a_multiple == 1 check would start failing) for every FUTURE Sync/Band
 * recording, with zero user-visible signal. D18: the primary is a
 * deliberate, persistent designation — its re-record must always
 * re-establish as exactly one base loop. e->clock.length itself is
 * deliberately left UNTOUCHED (unlike a true fresh defining recording,
 * finalize_master): a sibling may already be phase-locked to it, so the take
 * ends by itself after one base loop (le_sync_auto_full), as a fixed x1 does,
 * rather than ever changing the shared base a sibling depends on.
 * A useful side effect: this also closes the "someone else recorded
 * first, defining e->clock, before the primary's own first take"
 * mis-ordering le_sync_quantize_active's doc used to flag as a documented
 * limitation — the primary now always lands at multiple == 1 there too. */
static inline int le_is_reestablishing_primary(le_engine* e, int32_t ch) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (mode != LE_LOOPER_MODE_SYNC && mode != LE_LOOPER_MODE_BAND) return 0;
  return load_i32(&e->a_primary_track) == ch;
}

/* Whether the running take on channel [ch] has its length already, whatever
 * is played: a later take in Multi, or a primary recorded again beside
 * another loop (finalize_new_track's one-base-loop rule, whose guard on a
 * take already longer this repeats). */
static inline int le_take_length_is_set(le_engine* e, int32_t ch) {
  if (e->clock.length <= 0) return 0;
  if (le_effective_multiple(e) > 0) return 1;
  const le_track* t = &e->tracks[ch];
  return le_is_reestablishing_primary(e, ch) &&
         t->record_pos - t->record_start <= e->clock.length;
}

/* The state a Record press ends channel [ch]'s running take in. Rec/dub goes
 * on into overdub, but not from a take whose length is set: the overdub would
 * only go on capturing the same loop, and the press would seem to do nothing
 * (SEG-317). Left alone, that take still ends into overdub. */
static inline int32_t le_press_end_state(le_engine* e, int32_t ch) {
  return e->rec_dub && !le_take_length_is_set(e, ch) ? LE_TRACK_OVERDUBBING
                                                     : LE_TRACK_PLAYING;
}

/* The largest Sync/Band multiple (4, 2 or 1) at or below [k] that the
 * lane's capacity holds: a clamp never makes a x3, which no Sync length
 * allows (SEG-200). */
static inline int32_t le_sync_multiple_at_most(int32_t k, int32_t max_loop_frames,
                                        int32_t base) {
  const int32_t maxk = max_loop_frames / base;
  if (maxk >= 1 && k > maxk) k = maxk;
  if (k >= 4) return 4;
  if (k >= 2) return 2;
  return 1;
}

/* Whether [ch] is a Band section (#1323): a track not marked rhythm
 * (SEG-203). It does not matter which take times the rig: a section can. */
static inline int le_band_section(le_engine* e, int32_t ch) {
  return load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_BAND &&
         !(atomic_load_explicit(&e->a_rhythm_mask, memory_order_relaxed) &
           (1u << ch));
}

/* Whether a first take on [ch] over a running loop waits for the loop's top:
 * one that is fitted to the timing track, and any Band section, also once
 * the timing track is cleared. */
static inline int le_take_starts_at_top(le_engine* e, int32_t ch) {
  return le_sync_quantize_active(e, ch) || le_band_section(e, ch);
}

/* Whether [ch] is a section, the tracks that play one at a time: any Song
 * track, or a Band section. */
static inline int le_section(le_engine* e, int32_t ch) {
  return load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG ||
         le_band_section(e, ch);
}

/* float/double <-> atomic-bits helpers. The published metering/gain fields are
 * stored as _Atomic uint32_t/uint64_t bit patterns; these reinterpret without a
 * strict-aliasing violation. `static inline` here (like load_i32/store_i32) so
 * every engine TU shares one copy with no external symbol. */
static inline uint32_t f32_to_bits(float v) {
  uint32_t b;
  memcpy(&b, &v, sizeof(b));
  return b;
}
static inline float bits_to_f32(uint32_t b) {
  float v;
  memcpy(&v, &b, sizeof(v));
  return v;
}
static inline uint64_t f64_to_bits(double v) {
  uint64_t b;
  memcpy(&b, &v, sizeof(b));
  return b;
}
static inline double bits_to_f64(uint64_t b) {
  double v;
  memcpy(&v, &b, sizeof(v));
  return v;
}
static inline void store_f32(_Atomic uint32_t* slot, float v) {
  atomic_store_explicit(slot, f32_to_bits(v), memory_order_relaxed);
}
static inline float load_f32(_Atomic uint32_t* slot) {
  return bits_to_f32(atomic_load_explicit(slot, memory_order_relaxed));
}

/* Meter ballistics (SEG-114). A published meter peak rises at once to a new
 * block peak and otherwise falls at LE_METER_FALL_DB_PER_S, the digital peak
 * meter's 20 dB in 1.7 s (IEC 60268-18), so the UI's poll never misses a peak
 * between two reads and a falling level moves smoothly. The audio thread is
 * the only writer, so the published value is the meter's state. Below
 * LE_METER_FLOOR (-120 dBFS) it reads 0, so a silent meter reaches silence. */
#define LE_METER_FALL_DB_PER_S 11.8f
#define LE_METER_FLOOR 1e-6f

/* The gain a meter falls by over [frames] at [sr]. Once per callback. */
static inline float le_meter_fall_gain(uint32_t frames, int sr) {
  return expf(-LE_METER_FALL_DB_PER_S * (logf(10.0f) / 20.0f) *
              (float)frames / (float)(sr > 0 ? sr : 48000));
}

/* Publishes [block_peak] into the meter at [slot], held against the slot's
 * last value fallen by [fall]. A non-finite block (a blown-up chain) is not
 * held: NaN or Inf times the fall stays non-finite, so it would stick. */
static inline void le_meter_publish(_Atomic uint32_t* slot, float block_peak,
                                    float fall) {
  float held = load_f32(slot) * fall;
  if (!(held >= LE_METER_FLOOR) || !isfinite(held)) held = 0.0f;
  if (!isfinite(block_peak)) block_peak = 0.0f;
  store_f32(slot, block_peak > held ? block_peak : held);
}

/* Caches one chain's published channel handling into its DSP state, once per
 * buffer (slice 3e). Sets chan_any when any ACTIVE entry asks for something
 * other than stereo in, stereo out and unity level, so a chain at its defaults
 * costs one flag and fx_apply_chain never looks further.
 *
 * A rack edge sets it too, whatever the rack's channel handling: the rack's
 * crossfade (fx_rack_head) has to follow its pedals every sample, even while
 * its input and output sides are at their defaults, or a later edit to them
 * would land on a crossfade that stopped tracking. At the defaults every rack
 * step is exact identity, so this costs time, never bits.
 *
 * Returns whether any active entry carries a rack edge: such a chain has to
 * run even when every entry is LE_FX_NONE, because its rack's output side
 * still applies (the callers' has_fx). */
static inline int le_fx_chan_snapshot(le_fx_chan* chan, int32_t* out_any,
                                      int32_t count, _Atomic int32_t* a_in,
                                      _Atomic int32_t* a_out,
                                      _Atomic uint32_t* a_gl,
                                      _Atomic uint32_t* a_gr,
                                      _Atomic uint32_t* a_level,
                                      _Atomic int32_t* a_rack) {
  int32_t any = 0;
  int racked = 0;
  if (count < 0) count = 0;
  if (count > LE_FX_MAX) count = LE_FX_MAX;
  for (int32_t s = 0; s < count; ++s) {
    le_fx_chan* c = &chan[s];
    c->in_mode = load_i32(&a_in[s]);
    c->out_mode = load_i32(&a_out[s]);
    c->gl = load_f32(&a_gl[s]);
    c->gr = load_f32(&a_gr[s]);
    c->level = load_f32(&a_level[s]);
    c->rack = load_i32(&a_rack[s]);
    if (c->rack != 0) racked = 1;
    if (c->in_mode != LE_FX_CHAN_IN_STEREO ||
        c->out_mode != LE_FX_CHAN_OUT_STEREO || c->gl != 1.0f ||
        c->gr != 1.0f || c->level != 1.0f || c->rack != 0) {
      any = 1;
    }
  }
  *out_any = any;
  return racked;
}


#ifdef __cplusplus
}
#endif

/* Shared span rule; callers supply lengths from their own thread's view.
 * Zero lengths represent empty tracks and never participate in division. */
static inline int le_mode_span_fits(int32_t mode, int32_t base, int32_t len) {
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 1;
  if (base <= 0 || len <= 0) return 1;
  /* Multi: every track is one loop long (SEG-200). */
  if (mode == LE_LOOPER_MODE_MULTI) return len == base;
  /* Sync and Band: 1/2, 1, 2 or 4 primary loops, the Looper X's lengths. */
  return (int64_t)len * 2 == base || len == base ||
         (int64_t)base * 2 == len || (int64_t)base * 4 == len;
}

/* What `lap` becomes when the shared loop goes from `from` to `to` frames at
 * one tempo: the same share of it. */
static inline int32_t le_lap_move(int32_t lap, int32_t from, int32_t to) {
  if (from <= 0 || from == to) return lap;
  return (int32_t)(((int64_t)lap * to + from / 2) / from);
}

/* The loop length a take coming back counts its laps against (SEG-211), on a
 * running `loop`: its kept lap `back`, counted on a loop of `from` frames, or
 * the loop itself when it kept none. */
static inline int32_t le_returning_lap(int32_t back, int32_t from,
                                       int32_t loop) {
  return back > 0 ? le_lap_move(back, from, loop) : loop;
}

/* The shared loop a take coming back to a rig without one sets: one lap of
 * the take (`span`, as it was when the track emptied) at the tempo the rig had
 * last, when that lap was `back` on a loop of `from` frames. */
static inline int32_t le_returning_loop(int32_t span, int32_t back,
                                        int32_t from) {
  if (back <= 0 || from <= 0) return span;
  const int64_t loop = ((int64_t)span * from + back / 2) / back;
  return loop > 0 && loop <= INT32_MAX ? (int32_t)loop : span;
}

/* The loop length track [t]'s take counts its laps against: the clock it was
 * recorded on once a retime has moved it, else the running one; 0 without a
 * shared loop. */
static inline int32_t le_track_lap(le_engine* e, le_track* t) {
  const int32_t span = load_i32(&t->a_span_clock);
  return span > 0 ? span : load_i32(&e->a_master_len);
}

/* [a] x num / den, rounded; [a] where a factor is missing. */
static inline int32_t le_scaled_frames(int32_t a, int64_t num, int64_t den) {
  if (num <= 0 || den <= 0 || num == den) return a;
  return (int32_t)((double)a * (double)num / (double)den + 0.5);
}

/* The loop length a render's frames count their laps against (SEG-212): the
 * running clock at the tempo the render was made at. The clock itself while
 * no tempo change has moved its source. */
static inline int32_t le_render_ref_lap(le_engine* e, const le_render_ref* r) {
  const int32_t clock = load_i32(&e->a_master_len);
  if (clock <= 0 || r->span <= 0) return clock;
  le_track* t = &e->tracks[r->channel];
  if (atomic_load_explicit(&t->a_audio_rev, memory_order_acquire) !=
      r->audio_rev) {
    return r->lap > 0 ? r->lap : clock;
  }
  return le_scaled_frames(clock, r->span, le_track_play_span(e, t));
}

/* The lap of a Bounce result that comes back to a rig without a shared loop,
 * which that lap then sets: its own, or the whole result where the mode no
 * longer allows its length over that. */
static inline int32_t le_bounce_sole_lap(le_engine* e, const le_hist_entry* g) {
  return g->lap > 0 && le_mode_span_fits(load_i32(&e->a_looper_mode), g->lap,
                                         g->len)
             ? g->lap
             : g->len;
}

/* The loop length a filed side of a Bounce counts its laps against if it came
 * back to [t] now (SEG-212). The take that replaced it is live, and a mode
 * switch scales every lap alike, so the side's moves with that take's. Onto
 * an empty track there is no such take: the callback keeps the side's lap
 * current (a_bounce_lap). A side that re-clocks brings its own loop. */
static inline int32_t le_bounce_side_lap(le_engine* e, le_track* t,
                                         const le_hist_entry* g) {
  const int32_t clock = load_i32(&e->a_master_len);
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (clock <= 0) {
    return mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG
               ? 0
               : le_bounce_sole_lap(e, g);
  }
  /* Filed in Free or Song over a take: no lap to return to. */
  if (g->lap <= 0 && load_i32(&t->a_state) != LE_TRACK_EMPTY) return clock;
  if (g->master_len > 0) return g->lap;
  if (g->over_lap > 0) {
    return le_scaled_frames(g->lap, le_track_lap(e, t), g->over_lap);
  }
  const int32_t ch = (int32_t)(t - e->tracks);
  return le_returning_lap(load_i32(&e->a_bounce_lap[ch]), clock, clock);
}

/* The lap [b]'s target counts against once installed. */
static inline int32_t le_bounce_target_lap(le_engine* e,
                                           const le_bounce_bundle* b) {
  if (b->op != LE_BOUNCE_APPLY) {
    return le_bounce_side_lap(e, &e->tracks[b->channel], &b->target);
  }
  return b->reclock_to > 0 ? b->reclock_to : le_render_ref_lap(e, &b->render);
}

/* The loop a Redo of a Bounce sets in a rig without a shared one (as
 * le_return_predict does for a cleared take); 0 where [b] is not that. */
static inline int32_t le_bounce_return_loop(le_engine* e,
                                            const le_bounce_bundle* b) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  if (b->op != LE_BOUNCE_REDO || b->reclock_to > 0 || b->target.len <= 0 ||
      load_i32(&e->a_master_len) > 0 || mode == LE_LOOPER_MODE_FREE ||
      mode == LE_LOOPER_MODE_SONG) {
    return 0;
  }
  return le_returning_loop(le_bounce_sole_lap(e, &b->target),
                           load_i32(&e->a_bounce_lap[b->channel]),
                           load_i32(&e->a_dormant_len));
}

/* The master a re-clocking [b] sets: reclock_to at the tempo in force. 0 when
 * it does not re-clock. */
static inline int32_t le_bounce_master(le_engine* e,
                                       const le_bounce_bundle* b) {
  const int32_t clock = load_i32(&e->a_master_len);
  if (b->reclock_to <= 0) return 0;
  if (b->op == LE_BOUNCE_REDO &&
      load_i32(&e->tracks[b->channel].a_state) == LE_TRACK_EMPTY) {
    /* Onto an empty track no take measures the song: the result's kept lap
     * does (a_bounce_lap), as for its side lap. */
    return le_scaled_frames(b->target.lap, clock,
                            load_i32(&e->a_bounce_lap[b->channel]));
  }
  if (b->op == LE_BOUNCE_APPLY) {
    return le_scaled_frames(b->reclock_to, clock,
                            le_render_ref_lap(e, &b->render));
  }
  /* The live take's ratio to the song, now against when the side was filed. */
  const le_hist_entry* g = &b->target;
  return le_scaled_frames(
      b->reclock_to, (int64_t)clock * g->over_lap,
      (int64_t)le_track_lap(e, &e->tracks[b->channel]) * g->over_clock);
}

/* le_mode_span_fits for two takes that may come from different tempos
 * (SEG-209): lengths compare in laps of the loop each was recorded on
 * (le_track_lap), because a mode switch keeps the tempo and every take's
 * ratio to it (le_apply_mode_switch). Two takes on one loop compare their
 * frames. Across two loops the fractions are compared whole. */
static inline int le_mode_laps_fit(int32_t mode, int32_t base, int32_t base_lap,
                                   int32_t len, int32_t lap) {
  if (base_lap == lap || base_lap <= 0 || lap <= 0 || base <= 0 || len <= 0) {
    return le_mode_span_fits(mode, base, len);
  }
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 1;
  const int64_t b = (int64_t)base * lap, l = (int64_t)len * base_lap;
  if (mode == LE_LOOPER_MODE_MULTI) return l == b;
  return l * 2 == b || l == b || b * 2 == l || b * 4 == l;
}

/* le_mode_laps_fit for a mode switch, where the base take becomes the loop:
 * [lap] must stay a whole number of frames then too. Only a half or a
 * multiple as the base can break that. */
static inline int le_mode_take_fits(int32_t mode, int32_t base,
                                    int32_t base_lap, int32_t len,
                                    int32_t lap) {
  if (!le_mode_laps_fit(mode, base, base_lap, len, lap)) return 0;
  if (mode == LE_LOOPER_MODE_FREE || mode == LE_LOOPER_MODE_SONG) return 1;
  if (base_lap == lap || base_lap <= 0 || lap <= 0 || base <= 0 || len <= 0) {
    return 1;
  }
  return (int64_t)base * lap % base_lap == 0;
}

/* Whether the audio track [t] plays has used the tempo (a_slot_timed). */
static inline int le_track_timed(le_track* t) {
  const int32_t s = load_i32(&t->lanes[0].a_live);
  return s >= 0 && s < LE_POOL_SLOTS && load_i32(&t->a_slot_timed[s]);
}

/* Whether what is recorded holds the tempo (D6, SEG-278): some track has
 * content, and there is a beat grid, or a tempo that a recorded take or pass
 * used, or that a capture or an armed Record is about to. Loops recorded
 * before any tempo was set hold nothing, nor does a take that waits for the
 * external clock (#1228 Part 5): that clock sets the tempo until the take
 * begins. The callback's le_tempo_locked adds the count-in; control reads it
 * for the snapshot and for Clear tempo. */
static inline int le_tempo_held(le_engine* e) {
  const int tempo = load_i32(&e->a_tempo_source) != LE_TEMPO_SOURCE_NONE;
  int content = 0, used = load_i32(&e->a_loop_beats) > 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (tempo && load_i32(&t->a_pending) &&
        load_i32(&t->a_pending_trigger) != LE_ARM_CLOCK) {
      used = 1;
    }
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_EMPTY) continue;
    content = 1;
    if (tempo && (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
                  le_track_timed(t))) {
      used = 1;
    }
  }
  return content && used;
}

/* What a song-tempo change does now (#1179 Part 4a), from the published
 * state: the callback's le_tempo_follow_open, which also waits out a punch
 * tail or a seam deferral this view cannot see (engine_snapshot.c). */
int32_t le_tempo_follow_now(le_engine* e);

/* The shared clock's length retimed from [len] to [bpm], or 0 when it would
 * leave 1..max_loop_frames by more than a rounding. [ref_bpm] and [ref_len] are
 * the recorded reference; near it [bpm] becomes the recorded tempo. Reads
 * only published state otherwise, so either thread may ask. */
static inline int32_t le_retime_length(le_engine* e, float* bpm,
                                       float ref_bpm, int32_t ref_len,
                                       int32_t len) {
  if (ref_len <= 0 || !(ref_bpm > 0.0f)) {
    ref_bpm = load_f32(&e->a_tempo_bpm_bits);
    ref_len = len;
  }
  /* Plan 4.2 (4a M2): the new length is the beat count at the new tempo,
   * round(beats x frames_per_beat), so an external clock (#1228) finds the
   * loop on its beats. Within LE_TEMPO_SNAP_BPM of the recorded tempo (a
   * rounded display value, a tap pair, a MIDI tempo; 4a M1) the song
   * returns to the recorded tempo and length exactly, every take on its
   * span again. */
  const float off = *bpm > ref_bpm ? *bpm - ref_bpm : ref_bpm - *bpm;
  int64_t to;
  if (off < LE_TEMPO_SNAP_BPM) {
    *bpm = ref_bpm;
    to = ref_len;
  } else {
    int32_t num = load_i32(&e->a_ts_num);
    if (num <= 0) num = 4;
    const le_tempo_grid g = {*bpm, num, load_i32(&e->a_ts_den),
                             e->sample_rate > 0 ? e->sample_rate : 48000};
    to = llround((double)load_i32(&e->a_loop_beats) *
                 le_grid_frames_per_beat_unit(&g));
  }
  int32_t whole = 1;
  for (int c = 0; c < e->track_count; ++c) {
    const int32_t n = load_i32(&e->tracks[c].a_sync_divisor);
    if (load_i32(&e->tracks[c].a_state) != LE_TRACK_EMPTY && n > whole) {
      whole = n;
    }
  }
  to = (to + whole - 1) / whole * whole;
  /* A loop that was as long as can be at another device rate comes out a few
   * frames longer here (SEG-288). */
  const int64_t over = to - e->max_loop_frames;
  if (over > 0 && over <= whole + LE_RETIME_SLACK_FRAMES) {
    to = e->max_loop_frames / whole * whole;
  }
  return to < 1 || to > e->max_loop_frames ? 0 : (int32_t)to;
}

/* Comparisons reject non-finite values without accepting a partial pair. */
static inline int le_restored_tempo_valid(float bpm, int32_t source) {
  if (source == LE_TEMPO_SOURCE_NONE) return bpm == 0.0f;
  return source >= LE_TEMPO_SOURCE_MANUAL && source <= LE_TEMPO_SOURCE_DERIVED &&
         bpm >= 30.0f && bpm <= 300.0f;
}

/* The track a looper-mode switch measures the other spans against (accepted
 * design, slice 2), from the audio-thread view. The control gate uses the
 * same choice with effective lengths for commands that have not landed yet:
 *   - MULTI: the shortest populated take. Every Multi take is one loop
 *     long (SEG-200), so every other span must equal it.
 *   - SYNC / BAND: the crowned primary when it holds a take, else the lowest
 *     populated track (le_primary_reconcile's own choice); other spans must
 *     be 1/2, 1, 2 or 4 times it (le_mode_span_fits).
 * -1 when nothing is recorded. */
static inline int32_t le_mode_base_channel(le_engine* e, int32_t mode) {
  if (mode == LE_LOOPER_MODE_MULTI) {
    int32_t best = -1;
    int32_t best_len = 0;
    for (int32_t c = 0; c < e->track_count; ++c) {
      const int32_t len = load_i32(&e->tracks[c].lanes[0].a_len);
      if (len <= 0) continue;
      if (best < 0 || len < best_len) {
        best = c;
        best_len = len;
      }
    }
    return best;
  }
  const int32_t crowned = load_i32(&e->a_primary_track);
  if (crowned >= 0 && crowned < e->track_count &&
      load_i32(&e->tracks[crowned].lanes[0].a_len) > 0) {
    return crowned;
  }
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (load_i32(&e->tracks[c].lanes[0].a_len) > 0) return c;
  }
  return -1;
}

/* Whether something waits for the loop's top, which the clock runs on to with
 * no track running (SEG-201): a Play, or the Band section after one whose
 * stop has landed. */
static inline int le_wait_runs_loop(const le_engine* e) {
  return e->start_waits != 0u || (e->song_target >= 0 && e->song_edge == 2);
}

/* Whether the transport is HELD: no track is playing, recording, or
 * overdubbing and none waits for the loop's top, so the loop clock sits at
 * the top (advance_transport_frame's idle branch). The audio-thread twin of
 * le_transport_active on the control side — the unpark rule below fires only
 * from this state. */
static inline int le_transport_held(le_engine* e) {
  if (le_wait_runs_loop(e)) return 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const int32_t st = load_i32(&e->tracks[c].a_state);
    if (st == LE_TRACK_PLAYING || st == LE_TRACK_RECORDING ||
        st == LE_TRACK_OVERDUBBING) {
      return 0;
    }
  }
  return 1;
}

/* Forgets the anchor and any tempo change it was following (#1228 Part 3b). */
static inline void le_clock_lock_drop(le_engine* e) {
  e->lock_on = 0;
  e->lock_slip_due = 0;
  e->lock_off = 0;
  e->lock_retime = 0;
  e->lock_next_retime = 0;
  e->clock_tempo_held = 0;
}

/* The MIDI clock phase lock starts over (#1228 Part 3a): a new source, a new
 * session or sample rate. The next tempo-ready block takes a new anchor. */
static inline void le_clock_lock_reset(le_engine* e) {
  le_clock_time_reset(&e->clock_time);
  le_clock_lock_drop(e);
  atomic_store_explicit(&e->a_clock_detaches, 0u, memory_order_relaxed);
  atomic_store_explicit(&e->a_clock_spp_refused, 0u, memory_order_relaxed);
  e->clock_slips = 0;
  e->clock_slip_total = 0;
}

#endif /* SEGNO_ENGINE_PRIVATE_H */
