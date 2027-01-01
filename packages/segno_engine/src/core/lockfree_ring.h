/*
 * lockfree_ring.h — single-producer / single-consumer lock-free command ring.
 *
 * The control side (Dart, via FFI) is the sole producer; the real-time audio
 * callback thread is the sole consumer. push/pop are wait-free and perform no
 * allocation, making them safe to call from the audio callback.
 *
 * Capacity must be a power of two. The ring stores fixed-size POD commands so
 * heap-backed recipes are immutable and retained through the callback's
 * end-of-block publication before the control owner reclaims them.
 */
#ifndef SEGNO_LOCKFREE_RING_H
#define SEGNO_LOCKFREE_RING_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#include "segno_engine_api.h" /* LE_MAX_TRACKS: bounded preset payload */

#ifdef __cplusplus
extern "C" {
#endif

/* A single engine command. `code` is an le_command_code; the payload is a tagged
 * union keyed on `code` so each producer fills, and the audio thread reads, NAMED
 * fields — no bit-packing. The generic { arg_i, arg_f } arm (a C11 anonymous
 * struct, so simple commands keep using cmd.arg_i / cmd.arg_f directly) carries
 * the single-int / single-float commands (record, volume, mute, gain, …); the
 * named arms carry the addressed commands that previously field-packed their
 * arguments. For the monitor-lane commands, the `channel` field holds the input
 * index. Exactly one arm is valid per `code`; see apply_command. */
/* evt.frame of a retire no armed capture logged. */
#define LE_RETIRE_UNLOGGED UINT64_MAX

/* What a LE_CMD_FADE does with its image. */
typedef enum {
  LE_FADE_TOGGLE,  /* turns the track around, over the image's seconds */
  LE_FADE_INSTALL, /* takes the whole image */
  LE_FADE_TO,      /* heads for the image's target, unless it already does */
} le_fade_op;

typedef struct le_command {
  int32_t code;
  union {
    struct { /* generic single int + single float */
      int32_t arg_i;
      float arg_f;
    };
    struct { /* LE_PLOG_LOOP_LENGTH_LOCKED: the length (aliases arg_i) and
              * the loop position of its frame (SEG-226; 0 but after a snapped
              * late press, or in Free and Song a take that ended after its
              * frame was mixed, SEG-259). */
      int32_t len, position;
    } lock_log;
    struct { /* SET_CLICK_MODE: one callback-confirmed scalar request. */
      int32_t mode;
      uint32_t revision;
    } click;
    struct { /* SET_RECORD_START: one atomic pair with distinct edit intent. */
      int32_t value, edit_kind;
      uint32_t revision;
    } record_start;
    struct { /* SET_INPUT_MASK / SET_OUTPUT_MASK */
      int32_t channel;
      uint32_t mask;
    } trackmask;
    struct { /* MEASURE_LATENCY_PATH / CANCEL_LATENCY (#1270 Part 2) */
      int32_t output, input;
      float amplitude;
      uint32_t request;
    } latency;
    struct { /* SET_LANE_FX / SET_MONITOR_INPUT_FX (channel = input, lane unused) */
      int32_t channel, lane, index, type;
    } fx;
    struct { /* SET_LANE_FX_COUNT / SET_MONITOR_INPUT_FX_COUNT (channel = input)
              * pre_count is the leading Pre run (slice 3e); it rides the same
              * command as the count so the audio thread never sees a split
              * that names more Pre entries than the chain has. Owners with no
              * Pre stage (monitor, track, output) send 0. */
      int32_t channel, lane, count, pre_count;
    } fxcount;
    struct { /* lane int payload: SET_LANE_INPUT (input ch) / *_OUTPUT (mask) */
      int32_t channel, lane, value;
    } lanei;
    struct { /* lane float payload: SET_LANE_VOLUME / MUTE (+ monitor) */
      int32_t channel, lane;
      float value;
    } lanef;
    struct { /* LE_EVT_LAYER_RETIRED (audio -> control, on the evt_ring) */
      int32_t channel, slot;
      uint32_t generation;
      int32_t frames; /* the retired image's length: the track's own may be
                       * gone by the time the event is handled (a Clear) */
      uint64_t frame; /* the capture frame of the logged retire, or
                       * LE_RETIRE_UNLOGGED when no capture was armed */
    } evt;
    struct { /* LE_PLOG_RECORD_END (#819): which take on this channel finalized.
              * `channel` aliases the generic arm's arg_i, so the per-channel
              * events.log helpers that key off arg_i keep working unchanged;
              * `take_id` is the monotonic per-track counter (le_track.take_seq)
              * the offline renderer matches against the disarm manifest's
              * `takeId` to anchor the settled image by identity, not ordinal.
              * A take over a master also says where it began (SEG-276): its
              * first frame is `lead` frames before the entry's, at position
              * `start` of the loop. `lead` 0: a take that defined the loop. */
      int32_t channel, take_id, lead, start;
    } take;
    struct { /* LE_PLOG_PERF_ARMED (#262): the master loop phase at the exact
              * audio-thread frame LE_CMD_PERF_ARM applied. `master_len` == 0
              * means the capture armed with no master loop (Free/Song, or from
              * silence), and `position`/`iteration` are then both 0. */
      int32_t position, master_len, iteration;
      /* The engine frame (mod 2^32) of capture frame 0, the FX clock the
       * offline renderer anchors octaver hops to (#941, version 13). */
      uint32_t fx_clock;
    } perf_arm;
    struct { /* Mode/crown/defining RECORD: acknowledge typed producers. */
      int32_t value;
      uint32_t sequence;
      int32_t cancel_count_in; /* admission was an owned countdown cancellation */
      int32_t undo; /* an Undo ends the pass: a stop that waits is kept */
    } clock;
    struct { /* SET_CLOCK_SYNC (#1228): one complete sync vector. */
      int32_t port, follow_transport, loss_policy;
      uint32_t sequence;
    } clock_sync;
    struct { /* SET_LENGTH_PRESETS / SET_LOOPER_MODE. count == 0 means a
              * mode-only command; bars are copied, never caller-owned pointers. */
      int32_t mode;
      uint32_t sequence;
      int32_t count;
      int32_t bars[LE_MAX_TRACKS];
    } presets;
    struct { /* LE_CMD_FADE: op is an le_fade_op. */
      int32_t channel, slot, op;
      le_fade_image image;
    } fade;
    struct { int32_t channel; float amount, target, seconds; } fade_log;
    struct { /* LE_CMD_STOP_TRACK (SEG-201): a le_stop_when, whether no
              * other track is heard and whether a capture's end waits for its
              * grid. */
      int32_t channel;
      uint8_t when, last, grid, pad;
      float seconds;
    } stop_track;
    struct { /* LE_CMD_REVERSE (#1162): install == 0 toggles, 1 sets target. */
      int32_t channel, slot, install, target;
    } reverse;
    struct { /* LE_PLOG_REVERSE: the direction fact. read_index is the exact
              * dry index the callback reads at this frame (-1 on a material
              * reset, which carries no anchor); turn_frames the equal-gain
              * turn window the old head is still mixed over (0 = none). */
      int32_t channel, reversed, read_index, turn_frames;
    } reverse_log;
    struct { /* LE_CMD_SET_SPEED (#1179): the factor numer/denom. */
      int32_t slot, numer, denom;
    } speed;
    struct { /* LE_CMD_TRANSPOSE: install 0 steps by `semitones`, 1 sets it.
              * LE_CMD_TRANSPOSE_BYPASS: `semitones` is the on flag. */
      int32_t channel, slot, install, semitones;
    } transpose;
    struct { /* LE_PLOG_TRANSPOSE: stored and sounding pitch, the turn the
              * swap mixes over and the exact index in Q32.32. */
      int32_t channel;
      int8_t stored, effective;
      uint16_t turn_frames;
      uint32_t index_lo, index_hi;
    } transpose_log;
    struct { /* LE_CMD_SET_FOLLOW_TEMPO (#1179 Part 4a): channel -1 sets the
              * default (0/1), a track its override (-1 inherits). The Pitch
              * and Quantize settings too. */
      int32_t channel, slot, value;
    } follow;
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
    struct { /* LE_PLOG_CLOCK_SLIP (#1228 Part 3a): the frames the shared
              * clock moved, the turn window, the position and length after,
              * and the tracks that re-anchored. */
      int16_t slip;
      uint16_t turn_frames;
      int32_t position, length;
      uint32_t turned;
    } clock_slip_log;
    struct { /* LE_PLOG_CLOCK_TRANSPORT (perf_log_ring.h) */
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
    struct { /* LE_PLOG_SPEED: a track's head rate as numer/denom, the
              * equal-gain turn window the old head is still mixed over, and
              * the exact index the callback reads at this frame in Q32.32
              * (two words, so the payload stays 16 bytes and 4-aligned). */
      int32_t channel;
      uint8_t numer, denom;
      uint16_t turn_frames;
      uint32_t index_lo, index_hi;
    } speed_log;
    le_mix_settings mix;
    struct le_prepared_fx* recipe;
    struct { /* BACKING_LOAD / BACKING_STAGE_NEXT (#1200): an engine-owned
              * buffer (registered before the push), the caller's token and,
              * for LOAD, whether it starts playing. */
      struct le_backing_buffer* buffer;
      int32_t item, play;
    } backing;
    struct { /* LE_CMD_BOUNCE / _RECOVER (#1202): the bundle and its receipt. */
      struct le_bounce_bundle* bundle;
      int32_t slot;
    } bounce;
    struct { /* LE_CMD_RENDER_FREEZE (#1202): the engine-owned record, the job
              * id it is for, and the sources to freeze. */
      struct le_render_freeze* record;
      uint32_t id, mask;
    } render_freeze;
    struct {
      int32_t channel;
      uint32_t sequence;
      int32_t action;
      float trigger;
      le_record_image image;
      struct le_prepared_fx* recipes;
    } record_image;
    struct { int32_t channel; uint32_t image_id; int32_t state, phase; } restore_log;
    struct { /* LE_PLOG_PEEL (#1164): the slot now live, the slot filed as the
              * PEEL entry, and the track's dub_generation, so a reader can bind
              * the fact to the staged layer key {channel, slot, generation}. */
      int32_t channel, slot, previous;
      uint32_t generation;
    } peel_log;
    struct { /* LE_CMD_SET_LENGTH (#1168): publish `pool_slot` at `len` with
              * this multiple/division (and master, when `reclock` > 0), the
              * playhead mapped to (index - start) mod len. `receipt` is the
              * request slot, -1 for Undo/Redo; `image_id` the staged image;
              * `audio_rev` the track's a_audio_rev at admission. */
      int32_t channel, receipt, pool_slot, len, multiple, divisor, reclock,
          start;
      uint32_t image_id;
      uint32_t audio_rev; /* the content revision the image was read at */
      int32_t retempo; /* the entry's le_hist_entry.retempo (SEG-226) */
    } length;
    struct { /* LE_PLOG_LENGTH (#1168): the slot now live at `len` frames and
              * the image staged for it (0 = none). */
      int32_t channel, slot, len;
      uint32_t image_id;
    } length_log;
    struct { /* COMMIT_SESSION: exact recorded span and musical bar count. */
      int32_t base_frames, loop_beats;
    } session;
    struct {
      le_record_timing_settings settings;
      uint32_t revision;
    } timing;
    struct { /* LE_CMD_RESTORE_CLEAR: undo of an undoable clear. `state` is the
              * pre-clear LE_TRACK_*; `span` is the loop length the take
              * counted its laps against at the clear (le_hist_entry.span),
              * which re-establishes the grid when the rig has none (0: the
              * take's own len does). The multiple is derived from the
              * base, exactly as LE_CMD_REDO_FROM_EMPTY does. `anchor` is the
              * lap the take was played on (le_track_anchor, #854).
              * LE_CMD_REDO_FROM_EMPTY and LE_EVT_TAKE_CANCELLED carry the
              * channel, the take's len and its anchor here too.
              * `transforms`: the take comes back with the direction, the
              * Transpose and the head origin named here (a source of a Bounce
              * that has ended, #1202); 0 brings it back forward and at its
              * recorded pitch, as an ordinary Clear Undo does. */
      int32_t channel, len, state, span, anchor;
      float fade_amount;
      int32_t transforms, reversed, transpose_st;
      double head_origin;
    } restore;
  };
} le_command;

/* Fixed-capacity SPSC ring. `capacity` is a power of two; one slot is kept
 * empty to distinguish full from empty, so usable slots == capacity - 1. */
typedef struct le_ring {
  le_command* buffer;
  size_t capacity; /* power of two */
  size_t mask;     /* capacity - 1 */
  _Atomic size_t head; /* consumer index (audio thread reads) */
  _Atomic size_t tail; /* producer index (control thread writes) */
} le_ring;

/* Initialises `ring` to use `buffer` of `capacity` commands. `capacity` must be
 * a power of two and >= 2. Returns 1 on success, 0 on invalid arguments. */
int le_ring_init(le_ring* ring, le_command* buffer, size_t capacity);

/* Producer side. Returns 1 if the command was enqueued, 0 if the ring is full.
 * Wait-free; safe to call concurrently with le_ring_pop. */
int le_ring_push(le_ring* ring, le_command cmd);

/* Consumer side. Writes the next command into *out and returns 1, or returns 0
 * if the ring is empty. Wait-free; safe to call from the audio callback. */
int le_ring_pop(le_ring* ring, le_command* out);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_LOCKFREE_RING_H */
