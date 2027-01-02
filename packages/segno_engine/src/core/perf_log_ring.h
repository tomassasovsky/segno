/*
 * perf_log_ring.h — single-producer/single-consumer lock-free ring for
 * performance-recording event-log entries.
 *
 * lockfree_ring.h's le_ring carries POD commands from control -> audio; this is
 * a sibling ring for the reverse concern this part adds: while performance
 * capture is armed, every audibility-affecting command applied by the audio
 * thread (plus a handful of transport facts — record start/end, loop length
 * locked, layer retired) is tagged with the capture frame it occurred at and
 * pushed here, to be drained to disk by perf_drain.c's background thread (see
 * docs/formats/performance-event-log-format.md for the on-disk format and the
 * full audited command table).
 *
 * Two independent instances of this ring exist per le_perf_capture (see
 * engine_private.h): one with the AUDIO thread as producer (apply_command +
 * the per-frame transport-fact call sites), one with the CONTROL thread as
 * producer (the direct-atomic setters that bypass the command ring entirely —
 * FX/monitor params, the limiter, overdub feedback, and the common in-track
 * undo/redo swap). Each individual ring is strictly single-producer, matching
 * every other ring in this codebase; splitting by producer thread — rather
 * than trying to make one ring safe for two concurrent producers — is what
 * keeps both instances wait-free with zero new synchronization primitives.
 * The drain thread pops both every cycle and appends both streams to the same
 * events.log file; entries are monotonic in frame *within* each stream but the
 * two streams are not globally merged/sorted (see the format doc).
 */
#ifndef SEGNO_PERF_LOG_RING_H
#define SEGNO_PERF_LOG_RING_H

#include <stdatomic.h>
#include <string.h>
#include <stddef.h>
#include <stdint.h>

#include "lockfree_ring.h" /* le_command: reused as this ring's payload shape */

#ifdef __cplusplus
extern "C" {
#endif

/* Perf-log-only event codes (audio thread and control thread alike), numbered
 * apart from le_command_code's LE_CMD_ and LE_EVT_ ranges (0-42, 100) so the
 * two enums are never confused. Values below LE_PLOG_RECORD_START correspond
 * 1:1 to an audited LE_CMD_ code the entry's `cmd.code` field mirrors
 * verbatim (same code, same union arm) — see the audited table in
 * docs/formats/performance-event-log-format.md. Values from
 * LE_PLOG_RECORD_START on are transport facts / control-side-only concepts
 * with no corresponding LE_CMD_ code. */
typedef enum le_perf_log_code {
  LE_PLOG_RECORD_START = 300, /* a track actually began recording (immediate or
                               * a quantized ARM firing at the loop top). generic
                               * arm: arg_i = channel (arg_f unused). */
  LE_PLOG_RECORD_END = 301,   /* a track left RECORDING HAVING CAPTURED
                               * SOMETHING (stop, punch-out, or overdub
                               * toggle). `take` arm: {channel, take_id} — the
                               * monotonic per-track take id (le_track.take_seq)
                               * of the take that just finalized, so the offline
                               * renderer can anchor the disarm image by take
                               * IDENTITY (#819) rather than the old "first END
                               * while content-free" ordinal proxy. `channel`
                               * aliases the generic arm's arg_i. `lead`
                               * and `start` (events.log version 29, SEG-276)
                               * say where a take over a master began, which a
                               * capture armed inside it has no 300 for; 0 for
                               * a take that defined the loop. A take that
                               * captured nothing logs LE_PLOG_RECORD_ABORT
                               * (314) instead and never a 301. */
  LE_PLOG_LOOP_LENGTH_LOCKED = 302, /* the master loop length was (re)established
                                     * — first record finalize, a session
                                     * commit/import or a new timing track —
                                     * or the clock goes on from the top after
                                     * a hold (316). lock_log arm: len =
                                     * length in frames (aliases arg_i), and
                                     * position, where the clock goes on from
                                     * (events.log version 21, SEG-226; 0 in
                                     * older files). */
  LE_PLOG_LAYER_RETIRED = 303,      /* a completed overdub pass retired. evt arm:
                                     * channel, slot, generation, frames (mirrors
                                     * LE_EVT_LAYER_RETIRED's payload verbatim). */
  LE_PLOG_UNDO = 304, /* an undo succeeded (the common in-track swap; the
                       * to-EMPTY edge case logs via LE_CMD_UNDO_TO_EMPTY
                       * instead, applied on the audio thread). generic arm:
                       * arg_i = channel. */
  LE_PLOG_REDO = 305, /* a redo succeeded (the common in-track swap; the
                       * from-EMPTY edge case logs via LE_CMD_REDO_FROM_EMPTY
                       * instead). generic arm: arg_i = channel. */
  /* The next one reuses the `fx` arm {channel, lane, index, type}, but it has
   * no "type" or bare param index to carry alone — a param change needs
   * (channel, lane, effect-slot index, param 0..LE_FX_PARAMS-1, float value),
   * one field more than any existing arm has room for. Packed the same way
   * LE_CMD_SET_LANE_FX's own docs already pack channel/lane/index into one
   * int elsewhere in this ABI: `fx.index` carries LE_PLOG_FX_PARAM_PACK(index,
   * param) (below), and `fx.type` carries the float value bit-cast to int32
   * (see f32_to_bits / bits_to_f32 in engine_private.h — the same
   * reinterpretation already used for every atomic float field in this
   * engine, just applied to a plain local instead of an atomic slot). */
  LE_PLOG_SET_LANE_FX_PARAM = 306,    /* fx arm: channel, lane,
                                      * index=LE_PLOG_FX_PARAM_PACK(index,
                                      * param), type=bits(value). */
  /* 307, 312 and 313 were an input's chain until events.log version 31, which
   * logs it as LE_PLOG_LANE_INPUT. The files that hold them stay readable, so
   * no other fact takes their numbers. */
  LE_PLOG_SET_LIMITER = 308, /* generic arm: arg_i = enabled (0/1), arg_f =
                             * ceiling. */
  LE_PLOG_SET_OVERDUB_FEEDBACK = 309, /* generic arm: arg_f = feedback (0..1). */
  /* FX enable flips (control-side emission — the setters are direct atomic
   * stores that bypass the command ring, like the FX params above). The
   * per-slot code reuses the `fx` arm with `type` carrying the enabled bit,
   * the chain-level one rides the `lanef` arm (matching
   * LE_CMD_SET_LANE_MUTE's shape). */
  LE_PLOG_SET_LANE_FX_ENABLED = 310,    /* fx arm: channel, lane, index,
                                        * type = enabled (0/1). */
  LE_PLOG_SET_LANE_FX_CHAIN_ENABLED = 311, /* lanef arm: channel, lane,
                                           * value = enabled (0.0/1.0). */
  /* 317, not 315: 315 and 316 are taken FURTHER DOWN this enum
   * (LE_PLOG_PERF_ARMED and LE_PLOG_TRANSPORT_HELD), and duplicate
   * enumerator VALUES are legal C — the collision compiles silently and only
   * shows up as a renderer reading one arm of the union as the other. Codes
   * are on-disk wire values; pick the next free NUMBER, never the next line. */
  LE_PLOG_SET_TRACK_OVERDUB_FEEDBACK = 317, /* generic arm: arg_i = channel,
                                             * arg_f = feedback (0..1), or a
                                             * negative value = inherit the
                                             * global coefficient (309). */
  LE_PLOG_RECORD_ABORT = 314, /* a take died having captured NOTHING: either it
                               * left RECORDING (finalize_new_track's void
                               * branch: armed, then stopped before a single
                               * frame was written, so the track goes back to
                               * EMPTY), or — from events.log version 3 — a
                               * count-in was cancelled by the immediate-
                               * finalize primitive (#405), in which case no
                               * RECORD_START ever preceded it and the ABORT is
                               * UNPAIRED. generic arm: arg_i = channel. Its
                               * own code, not a 301, so that perf_render.c's
                               * disarm-image anchor — which keys on RECORD_END
                               * — never sees it (#264). The derivation lives
                               * at that anchor, next to the rule it
                               * protects. */
  /* Transport facts fired from inside the audio thread's command drain /
   * per-frame loop, carrying the exact sample-accurate frame. Both are new in
   * events.log version 4 (#262). */
  LE_PLOG_SOURCE_APPLIED = 322, /* restore_log: a staged history image became the
                                 * channel's live source at this exact mixer
                                 * frame — {channel, image_id, state, phase}.
                                 * Every callback-applied history transition
                                 * (Clear Undo, layer Undo/Redo, Redo-from-empty)
                                 * logs one; a channel may carry several per
                                 * capture, and a reader switches images on each
                                 * (events.log version 6, #1143). */
  LE_PLOG_SOURCE_TRANSPORT = 323, /* restore_log: same image, new state/phase.
                                   * image_id 0 with state EMPTY = provenance
                                   * lost (a slot became live without a staged
                                   * image, a take is recorded over one, or
                                   * the head jumps before an overdub pass
                                   * retires): the stem is not
                                   * reconstructible. */
  LE_PLOG_FADE = 321, /* fade_log: exact callback image, including arm/reset */
  LE_PLOG_PEEL = 325, /* peel_log: a Peel succeeded (#1164) — {channel, slot
                       * now live, previous slot filed as PEEL, dub_generation},
                       * the control-side admission record like 304/305; the
                       * callback's 322 names the staged image it mixes and is
                       * the authoritative image name. events.log version 7,
                       * shared with Reverse's 324. */
  LE_PLOG_PERF_ARMED = 315,   /* LE_CMD_PERF_ARM applied: the master loop phase
                               * at capture frame 0. `perf_arm` arm: {position,
                               * master_len, iteration}. The offline renderer's
                               * arm-image anchor and its no-lock RECORD_END
                               * phase math read this instead of the race-stale
                               * armSnapshot.clockFrame the control thread
                               * sampled BEFORE lane capture (the #262 root
                               * cause); it also carries the loop iteration, so
                               * a multi-loop arm image's sub-cycle is no longer
                               * ambiguous (#260). Exactly one per capture.
                               * From events.log version 13 it also carries
                               * fx_clock, the engine frame of capture frame 0
                               * (#941). */
  LE_PLOG_TRANSPORT_HELD = 316, /* the shared transport became HELD mid-capture:
                                 * nothing is playing/recording/overdubbing, so
                                 * advance_transport_frame pins the loop clock
                                 * to position 0 (engine_process.c's all-idle
                                 * branch). Edge-triggered — logged once when the
                                 * hold begins, not every held frame. generic
                                 * arm: arg_i = the clock position it was pinned
                                 * FROM. Lets the renderer's phase math see a
                                 * clock the engine froze rather than silently
                                 * running it forward. */
  LE_PLOG_SET_OUTPUT_FX_PARAM = 318,
  LE_PLOG_SET_OUTPUT_FX_ENABLED = 319,
  LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED = 320,
  LE_PLOG_REVERSE = 324, /* reverse_log: a track's read direction (#1162,
                          * events.log version 7) — every accepted toggle or
                          * install carries the exact read index the callback
                          * continues from and its turn window; every material
                          * reset logs forward with read_index -1; a reversed
                          * track also logs its index at PERF_ARM. 325 is
                          * reserved for Peel; do not take it. */
  LE_PLOG_LENGTH = 326, /* length_log: a length edit, or its Undo/Redo,
                         * applied (#1168) — {channel, slot now live, len,
                         * image_id}; the callback's 322 at the same frame
                         * names the same staged image. events.log version
                         * 10. */
  LE_PLOG_SPEED = 327, /* speed_log: a track's head rate (#1179, events.log
                        * version 8) with the exact index in Q32.32 — at every
                        * accepted Speed change (each track), at PERF_ARM and
                        * at a material reset for a track not at 1x, and after
                        * every 322/323 a track logs while reading off whole
                        * samples, whose phase is only the integral part. */
  LE_PLOG_TRANSPOSE = 328, /* transpose_log: what a track SOUNDS (#1179 Part
                            * 3a, events.log version 9) — at every change of
                            * its sounding pitch (render engaged, dry
                            * fallback, bypass) with the exact index, and at
                            * PERF_ARM for a track sounding transposed. */
  LE_PLOG_HEAD_SPAN = 329, /* span_log: the span a track's take plays over
                            * (#1179 Part 4a, events.log version 11), so the
                            * head's rate is speed * len / play_len — at a
                            * retime for every following track, at a Follow
                            * setting change, at a material change to or
                            * from another span, and at PERF_ARM. */
  LE_PLOG_RETIME = 330, /* retime_log: a song-tempo change that retimed the
                         * shared clock with content (#1179 Part 4a): the new
                         * length and the position it continues from. */
  LE_PLOG_SOURCE_LEN = 331, /* lanei {channel, bridge, out_len}: the length
                             * of the render a track sounds (#1179 Part 4a-ii,
                             * events.log version 12), 0 for the take itself
                             * or a render of its own length; logged just
                             * before every 328, so a stretch render (Pitch
                             * Unchanged across a retime) replays at its
                             * length. `bridge` (version 15, #1675) is 1 when
                             * that source plays through the pitch bridge
                             * (engine_bridge.h) while its stretch render is
                             * pending; 0 in older files. */
  LE_PLOG_FX_TEMPO = 332, /* fx_tempo_log: the effect chains' musical time
                           * (#887 part 10, events.log version 14), at every
                           * anchor the engine moves it to (a loop top, a
                           * tempo or time-signature change) and at PERF_ARM:
                           * from this frame the beat is beat + (f - frame)
                           * * qpf. A render with none runs at 120 BPM from
                           * beat 0. */
  LE_PLOG_HEARD_SOURCE = 333, /* lanei {channel, lane, value}: what a lane
                               * that holds a heard image plays from this
                               * frame (#1713, events.log version 16), one of
                               * LE_PLOG_HEARD_* below. Logged at a block's
                               * first frame for every such lane at its first
                               * block after PERF_ARM, and at every change. */
  LE_PLOG_FX_CHORDS = 334, /* generic arm: arg_i = the chords the
                            * Harmonizer's Auto mode sings on from this frame
                            * (SEG-85, events.log version 19), packed as
                            * le_fx_tempo::chords. Logged at PERF_ARM and at
                            * every change; a render with none sings on
                            * A major (0), so an arm on that logs nothing. */
  LE_PLOG_LANE_FX_ENTRY = 335, /* fx_entry_log: a lane recipe applied
                                * (SEG-199, events.log version 22): what one
                                * slot holds from this frame, its type, switch
                                * and channel handling, and whether the entry
                                * is new there. After the recipe's
                                * LE_PLOG_SET_LANE_FX_CHAIN_ENABLED and
                                * LE_CMD_SET_LANE_FX_COUNT, one per slot of the
                                * chain, each followed by the settings that
                                * moved (306), then one per slot that left it.
                                * A new entry starts at its type's defaults. */
  LE_PLOG_TRACK_GATE = 336, /* gate_log: how loud a track holding a take was at
                             * PERF_ARM (SEG-70, events.log version 23): its
                             * play gain, and, inside a Stop's fade, its
                             * tail's (#1400), each with the index it read
                             * last. The renderer's fades start from them; a
                             * track with none is at its gate. */
  LE_PLOG_LIVE_TRACK = 337, /* live_log: the track whose chain the player hears
                             * inputs through from this frame, and those inputs
                             * (SEG-125, events.log version 28); -1 and none
                             * when every input is on its ordinary path. At
                             * every change, and at PERF_ARM for a track heard
                             * then. The two paths crossfade over 10 ms from
                             * here; the renderer has no live input and skips
                             * it. */
  LE_PLOG_INPUT_HEARD = 338, /* input_log: how a captured input is heard from
                             * this frame (SEG-349, events.log version 31):
                             * whether its chain runs, and the gain after it,
                             * which starts at `gain` on this frame and moves
                             * to 1 (OPEN) or 0 by le_gate_step. The gain
                             * holds the input's switch, its mute, the tuner's
                             * and the gate of While recording, and not its
                             * volume and pan (34, 64). Silent and not running
                             * until the first one; logged when either stops
                             * going on as the last one said. */
  LE_PLOG_CLOCK_TRANSPORT = 348, /* clock_transport_log: an external clock's
                             * Start, Stop or Continue applied (#1228 Part 4,
                             * events.log version 25). After a Start or
                             * Continue the shared clock goes on from
                             * `position`. Each track that starts or stops
                             * logs its own Play or Stop beside it; one that
                             * already played and starts again logs
                             * LE_PLOG_HEAD_SPAN. */
  LE_PLOG_CLOCK_SLIP = 349, /* clock_slip_log: an external MIDI clock's drift
                             * corrected (#1228 Part 3a, events.log version
                             * 20): the shared clock moved `slip` frames to
                             * `position` of `length`, and every track in
                             * `turned` re-anchored `slip` song frames on
                             * under a `turn_frames` window (a window still
                             * mixing carried), as the callback does. */
  LE_PLOG_CLOCK_LOST = 350, /* clock_lost_log: the external clock was lost
                             * while Synced (#1228 Part 5, events.log version
                             * 26), logged after what it did: the takes'
                             * RECORD_END, and a Stop (3) for each track it
                             * stopped. The shared clock goes on. */
  LE_PLOG_TRACK_TAILS_CUT = 360, /* generic arm: arg_i = channel. Every effect
                                  * tail of the track ended at this frame, its
                                  * settings kept (SEG-64, events.log version
                                  * 27): a Bounce rendered with Wrap tails
                                  * cleared this source, and the result's first
                                  * lap carries the tails instead. Logged just
                                  * before the source's LE_CMD_CLEAR. */
} le_perf_log_code;

/* LE_PLOG_HEARD_SOURCE's value: the lane plays its clean take through its
 * chain (source CLEAN); its image (source HEARD); or its clean take because
 * its source render cannot play the image at the track's pitch yet (source
 * HEARD, a render made before the image was). A change crossfades over
 * 10 ms either way. */
enum {
  LE_PLOG_HEARD_CLEAN = 0,
  LE_PLOG_HEARD_IMAGE = 1,
  LE_PLOG_HEARD_UNAVAILABLE = 2,
};

/* The lanes that stand for another chain in the codes of a lane's:
 * LE_CMD_SET_LANE_FX and _FX_COUNT, LE_PLOG_SET_LANE_FX_PARAM, _ENABLED and
 * _CHAIN_ENABLED, and LE_PLOG_LANE_FX_ENTRY, whose lane is a byte (255 and
 * 254 there). TRACK is the track's own chain, its Track stage (SEG-362,
 * events.log version 30); INPUT is the chain of the input that `channel`
 * names (SEG-349, version 31). LE_CMD_SET_TRACK_FX and _FX_COUNT, and from
 * version 31 LE_CMD_SET_MONITOR_INPUT_FX and _FX_COUNT, are never in the
 * file. */
enum { LE_PLOG_LANE_TRACK = -1, LE_PLOG_LANE_INPUT = -2 };

/* LE_PLOG_INPUT_HEARD's flags. RUNS is the chain: one that does not run keeps
 * its echoes for when it runs again, unless RESTARTED says that it comes in
 * from bypass, through its enable ramps. */
enum {
  LE_PLOG_INPUT_RUNS = 1,
  LE_PLOG_INPUT_RESTARTED = 2,
  LE_PLOG_INPUT_OPEN = 4,
};

/* LE_PLOG_LANE_FX_ENTRY's flags. Without RENEWED the slot's DSP state goes
 * on; with it the state is reset, and the entry ramps in from bypass
 * (FROM_BYPASS) or plays at full from its first frame, as the live slot's
 * enable ramp stood when the recipe landed. CHAIN_ON is the chain's own
 * switch. The recipe's switches stand over a 310 or 311 of the same frame that
 * follows it in the file: that press came first (the control thread logs it,
 * and none is taken between a recipe's admission and its landing), but its
 * ring is written after the callback's. */
enum {
  LE_PLOG_FX_ENTRY_ENABLED = 1,
  LE_PLOG_FX_ENTRY_RENEWED = 2,
  LE_PLOG_FX_ENTRY_FROM_BYPASS = 4,
  LE_PLOG_FX_ENTRY_CHAIN_ON = 8,
};

/* Pack/unpack helpers for LE_PLOG_SET_LANE_FX_PARAM's
 * `fx.index` field (see above) — one definition shared by both emission call
 * sites (engine_commands.c) and any future decoder, so the packing formula
 * exists in exactly one place rather than being reproduced by hand wherever
 * it's needed. */
#define LE_PLOG_FX_PARAM_PACK(index, param) (((index) << 8) | (param))
#define LE_PLOG_FX_PARAM_INDEX(packed) ((packed) >> 8)
#define LE_PLOG_FX_PARAM_PARAM(packed) ((packed) & 0xff)

/* One logged event: the capture frame it occurred at (frames elapsed since
 * arm, same epoch as a_perf_frames/the PCM captures — see perf_drain.c), plus
 * an le_command-shaped payload (code + the same tagged union apply_command
 * already reads/writes, reused verbatim for entries whose `code` is an
 * audited LE_CMD_*; le_perf_log_code entries reuse whichever arm fits their
 * own payload, documented per code above). */
/* Performance facts are primitive commands only. Keep their named 16-byte
 * payload independent from the larger in-process transaction union. */
typedef struct le_log_command {
  int32_t code;
  union {
    struct { int32_t arg_i; float arg_f; };
    struct { int32_t len, position; } lock_log; /* 302, SEG-226 */
    struct { int32_t channel; uint32_t mask; } trackmask;
    struct { int32_t channel, lane, index, type; } fx;
    struct { int32_t channel, lane, count, pre_count; } fxcount;
    struct { int32_t channel, lane, value; } lanei;
    struct { int32_t channel, lane; float value; } lanef;
    struct { int32_t channel, slot; uint32_t generation; int32_t frames; } evt;
    struct { int32_t channel, take_id, lead, start; } take; /* 301, SEG-276 */
    struct { int32_t channel; float amount, target, seconds; } fade_log;
    struct { int32_t channel, reversed, read_index, turn_frames; } reverse_log;
    struct {
      int32_t channel;
      uint8_t numer, denom;
      uint16_t turn_frames;
      uint32_t index_lo, index_hi;
    } speed_log;
    struct {
      int32_t channel;
      int8_t stored, effective;
      uint16_t turn_frames;
      uint32_t index_lo, index_hi;
    } transpose_log;
    struct { /* LE_PLOG_HEAD_SPAN: the span a track's take plays over (0 =
              * its own length), the turn window still mixing the old head
              * and the exact index in Q32.32. */
      int16_t channel;
      uint16_t turn_frames;
      int32_t play_len;
      uint32_t index_lo, index_hi;
    } span_log;
    struct { /* LE_PLOG_RETIME: the song tempo and the master length and
              * position it retimed the shared clock to. */
      float bpm;
      int32_t length, position, bars;
    } retime_log;
    struct { /* LE_PLOG_CLOCK_SLIP: the frames the shared clock moved, the
              * turn window, the position and length after, and the tracks
              * that re-anchored. */
      int16_t slip;
      uint16_t turn_frames;
      int32_t position, length;
      uint32_t turned;
    } clock_slip_log;
    struct { /* LE_PLOG_CLOCK_TRANSPORT: the MIDI byte (0xFA, 0xFB, 0xFC),
              * the tracks it started, or for a Stop the ones a Continue
              * plays, and the shared clock's position and length (0 with
              * none). */
      int32_t status;
      uint32_t tracks;
      int32_t position, length;
    } clock_transport_log;
    struct { /* LE_PLOG_CLOCK_LOST (#1228 Part 5): le_clock_loss_policy, the
              * tracks whose take or overdub it ended, those it stopped (with
              * Stop loops), and 0: no take is cut. */
      int32_t policy;
      uint32_t takes, stopped, cut_frames;
    } clock_lost_log;
    struct { /* LE_PLOG_LANE_FX_ENTRY: what one slot of a lane's chain holds
              * from this frame. */
      uint8_t channel, lane, index, flags; /* LE_PLOG_FX_ENTRY_* */
      uint8_t in_mode, out_mode, type, rack; /* le_fx_type, LE_FX_RACK_* */
      float placement, level;
    } fx_entry_log;
    struct { /* LE_PLOG_TRACK_GATE: a fading voice of a track at the arm: its
              * play gain (tail 0) or its Stop's tail (tail 1), and the index
              * it read last, in Q32.32. */
      uint8_t channel, tail;
      uint16_t pad;
      float gain;
      uint32_t index_lo, index_hi;
    } gate_log;
    struct { /* LE_PLOG_INPUT_HEARD */
      uint8_t input, flags; /* LE_PLOG_INPUT_* */
      uint16_t pad;
      float gain;
    } input_log;
    struct { /* LE_PLOG_LIVE_TRACK: the track, -1 for none, and a bit for each
              * input heard through it. */
      int32_t track;
      uint32_t pad, inputs_lo, inputs_hi;
    } live_log;
    struct { /* LE_PLOG_FX_TEMPO: the chains' musical time from this frame
              * (le_fx_tempo): the beat in quarter notes (a double's bits),
              * the quarter notes a frame advances and the time signature. */
      uint32_t beat_lo, beat_hi;
      float qpf;
      uint8_t num, den;
      uint16_t pad;
    } fx_tempo_log;
    struct { int32_t channel; uint32_t image_id; int32_t state, phase; } restore_log;
    struct { int32_t channel, slot, previous; uint32_t generation; } peel_log;
    struct { int32_t channel, slot, len; uint32_t image_id; } length_log;
    struct { int32_t position, master_len, iteration; uint32_t fx_clock; } perf_arm;
    struct { int32_t value; uint32_t sequence; } clock;
    struct { int32_t base_frames, loop_beats; } session;
  };
} le_log_command;

/* Explicit extraction also handles the transaction union's stronger alignment:
 * never assume a le_command payload starts four bytes after its code. */
static inline int le_log_extract(const le_command* command, le_log_command* out) {
  if (command->code == LE_CMD_RESET_TRANSFORMS || command->code == LE_CMD_FADE ||
      command->code == LE_CMD_REVERSE || command->code == LE_CMD_SET_SPEED ||
      command->code == LE_CMD_TRANSPOSE ||
      command->code == LE_CMD_TRANSPOSE_BYPASS ||
      command->code == LE_CMD_SET_LENGTH ||
      command->code == LE_CMD_SET_FOLLOW_TEMPO ||
      command->code == LE_CMD_SET_PITCH_MODE ||
      command->code == LE_CMD_SET_LOOP_QUANTIZE ||
      command->code == LE_CMD_LOOP_QUANTIZE_BYPASS ||
      command->code == LE_CMD_SET_MIX ||
      command->code == LE_CMD_RECORD_IMAGE ||
      command->code == LE_CMD_SET_LENGTH_PRESETS ||
      command->code == LE_CMD_RENDER_FREEZE ||
      command->code == LE_CMD_BOUNCE ||
      command->code == LE_CMD_BOUNCE_RECOVER ||
      command->code == LE_CMD_STOP_TRACK) return 0;
  out->code = command->code;
  memcpy(&out->arg_i, &command->arg_i, 16);
  return 1;
}

typedef struct le_perf_log_entry {
  uint64_t frame;
  le_log_command cmd;
} le_perf_log_entry;

/* Fixed-capacity SPSC ring of le_perf_log_entry. `capacity` is a power of two;
 * one slot is kept empty to distinguish full from empty, so usable slots ==
 * capacity - 1. */
typedef struct le_perf_log_ring {
  le_perf_log_entry* buffer;
  size_t capacity; /* power of two */
  size_t mask;     /* capacity - 1 */
  _Atomic size_t head; /* consumer index (drain thread reads) */
  _Atomic size_t tail; /* producer index */
} le_perf_log_ring;

/* Initialises `ring` to use `buffer` of `capacity` entries. `capacity` must be
 * a power of two and >= 2. Returns 1 on success, 0 on invalid arguments. */
int le_perf_log_ring_init(le_perf_log_ring* ring, le_perf_log_entry* buffer,
                          size_t capacity);

/* Producer side. Returns 1 if the entry was enqueued, 0 if the ring is full
 * (the caller counts this as one dropped log event — see LE_PLOG overrun
 * accounting in the emitting call sites). Wait-free. */
int le_perf_log_ring_push(le_perf_log_ring* ring, le_perf_log_entry entry);

/* Consumer side. Writes the next entry into *out and returns 1, or returns 0
 * if the ring is empty. Wait-free; safe to call from the drain thread. */
int le_perf_log_ring_pop(le_perf_log_ring* ring, le_perf_log_entry* out);

/* Consumer side. Copies the next entry into *out without consuming it and
 * returns 1, or returns 0 if the ring is empty. Wait-free; the drain thread
 * uses it to leave an entry for a later cycle. */
int le_perf_log_ring_peek(le_perf_log_ring* ring, le_perf_log_entry* out);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_PERF_LOG_RING_H */
