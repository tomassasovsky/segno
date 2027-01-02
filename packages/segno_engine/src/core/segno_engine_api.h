/*
 * segno_engine_api.h — the C ABI exposed to Dart via FFI.
 *
 * This is the single header consumed by ffigen. Everything here is POD or an
 * opaque handle; no C++; no callbacks into Dart. The audio callback that backs
 * this API performs no allocation, locking, or I/O (see engine.c).
 *
 * Scope: device lifecycle, per-input live monitoring, level metering, a loopback
 * round-trip latency harness, the lock-free command ring, and a multi-track,
 * multi-lane looper. Each track owns up to LE_MAX_LANES lanes; a lane records
 * one hardware input into its own clean mono buffer (never merged with sibling
 * lanes) with per-lane routing / volume / mute / effects, while the track owns
 * the shared transport (record / master-loop length / overdub / loop playback /
 * loop multiples / clear) and one undo span across all its lanes.
 */
#ifndef SEGNO_ENGINE_API_H
#define SEGNO_ENGINE_API_H

#include <stdint.h>

/* Maximum number of hardware input/output channels the engine opens and routes.
 * Per-track buffers are mono; tracks record from one input channel and play to
 * any subset of the output channels (see le_track_snapshot.output_mask). */
#define LE_MAX_CHANNELS 32

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#define LE_EXPORT __declspec(dllexport)
#else
#define LE_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

/* Result codes returned by lifecycle calls. */
typedef enum le_result {
  LE_OK = 0,
  LE_ERR_INVALID = -1,       /* null handle or bad argument */
  LE_ERR_ALREADY_RUNNING = -2,
  LE_ERR_NOT_RUNNING = -3,
  LE_ERR_DEVICE = -4,        /* miniaudio failed to init/start the device */
  LE_ERR_UNSUPPORTED = -5,   /* a plugin's bus topology is not a stereo (or
                              * mono-adaptable) effect — instrument / multi-bus /
                              * sidechain / wrong channel count (D-BUS); an
                              * audio file outside the decoder's whitelist
                              * (#1200) */
  LE_ERR_CAPACITY = -6,      /* a requested allocation would exceed engine
                              * capacity (A6, D17): N bars of the current
                              * signature at the slowest possible tempo (30
                              * BPM) would not fit in max_loop_frames; or a
                              * tempo at which the loops would not */
  LE_ERR_MODE_MISMATCH = -7, /* history would not fit the current mode/clock */
  LE_ERR_NOT_READY = -8,     /* a pending command/report prevents a safe decision */
  LE_ERR_REVERSED = -9,      /* a punch-in on a reversed track (#1162): overdub
                              * is unavailable while Reverse is on */
  LE_ERR_TRANSFORMED = -10,  /* a record or overdub while Speed is not 1x,
                              * or a punch-in on a transposed track or one
                              * playing at another span than its take's
                              * (#1179): capture never writes under playback
                              * it does not hear */
  /* -11 belongs to pitch/time (#1179); -12 and -13 to the backing
   * player (#1200); -14 and -15 to instruments (#1197; the numbering
   * ledger). */
  LE_ERR_TOO_LONG = -12, /* a backing file over LE_BACKING_MAX_SECONDS (#1200) */
  LE_ERR_NO_INSTRUMENT = -14, /* a note for an instrument slot with no patch
                               * (#1197); returned only by the single-event
                               * API, never by a batch */
  LE_ERR_UNKNOWN_PATCH = -15, /* a patch index this build does not define */
  LE_ERR_NO_COMMON_CYCLE = -16, /* render recipe (#1202): the selected tracks'
                                 * lengths share no common cycle within the
                                 * cap; a chosen length is required */
  LE_ERR_TRACKS_CHANGED = -17,  /* render recipe (#1202): a source's material
                                 * changed after the render froze it */
  LE_ERR_NOT_FOUND = -18,    /* the file (or a directory on its path) does not
                              * exist (#1198) */
  LE_ERR_TRUNCATED = -19,    /* the file exists but is shorter than the range
                              * it must hold (#1198) */
  LE_ERR_EXTERNAL_CLOCK = -20, /* tempo is owned by an external MIDI clock
                                * source (#1228); select Internal first */
  LE_ERR_SYNC_LOCKED = -21,    /* the clock source cannot change while a track
                                * records, overdubs, is armed or counting in */
  LE_ERR_WOULD_CLEAR = -22,    /* le_engine_reopen with keep_material: the
                                * device negotiated another sample rate or loop
                                * cap, which would clear the loops; nothing was
                                * cleared and the device is closed again */
} le_result;

/* Latency-harness phase, mirrored in le_snapshot.latency_state. */
typedef enum le_latency_state {
  LE_LATENCY_IDLE = 0,
  LE_LATENCY_MEASURING = 1, /* impulse emitted, waiting for it to return */
  LE_LATENCY_DONE = 2,      /* measured_latency_ms is valid */
  LE_LATENCY_TIMEOUT = 3,   /* no loopback detected within the window */
  LE_LATENCY_CANCELLED = 4, /* cancelled (le_engine_cancel_latency, a device
                             * loss, or a take running when it was asked);
                             * the record offset is unchanged */
} le_latency_state;

/* le_engine_measure_latency_path's `input` for the interface's own loopback
 * channels (the excluded-input mask) rather than one physical input. */
#define LE_LATENCY_LOOPBACK_INPUT 0xFFFF

/* Per-track state machine, mirrored in le_snapshot.track_state. */
typedef enum le_track_state {
  LE_TRACK_EMPTY = 0,
  LE_TRACK_RECORDING = 1,    /* capturing the first pass (defines the loop) */
  LE_TRACK_OVERDUBBING = 2,  /* summing input into the existing loop */
  LE_TRACK_PLAYING = 3,
  LE_TRACK_STOPPED = 4,      /* buffer retained, playback halted */
} le_track_state;

/* Where the current tempo came from, mirrored in le_snapshot.tempo_source
 * (D7 precedence). MANUAL and TAPPED are last-writer-wins; DERIVED is set only
 * when a defining loop finalizes with sync on and the source was NONE (a set
 * tempo is never re-derived); EXTERNAL is reserved for the Phase E MIDI-clock
 * follower (#1228): written once per beat while an external clock source is
 * selected and the tempo is not locked. A DERIVED tempo goes with the loop
 * that produced it (SEG-117): when every track is empty again the source
 * returns to NONE, and an undo of that clear brings it back. A MANUAL or
 * TAPPED tempo survives the clear (D6). */
typedef enum le_tempo_source {
  LE_TEMPO_SOURCE_NONE = 0,     /* no tempo set; tempo_bpm reads 0 */
  LE_TEMPO_SOURCE_MANUAL = 1,   /* LE_CMD_SET_TEMPO */
  LE_TEMPO_SOURCE_TAPPED = 2,   /* LE_CMD_TAP_TEMPO */
  LE_TEMPO_SOURCE_DERIVED = 3,  /* derived from a defining loop (D7) */
  LE_TEMPO_SOURCE_EXTERNAL = 4, /* the selected MIDI clock source (#1228) */
} le_tempo_source;

/* Click (metronome) audibility mode, mirrored in le_snapshot.click_mode — a
 * 4-value mode per the Sheeran manual §5.9.1, replacing the old boolean
 * metronome (D5). It gates WHEN the click voice sounds; WHERE it sounds is the
 * click output mask (le_engine_set_click_output — default no outputs).
 * Count-in clicks are audible in every mode except OFF while counting. */
typedef enum le_click_mode {
  LE_CLICK_OFF = 0,       /* never audible (count-ins still run, silently) */
  LE_CLICK_REC = 1,       /* while any track records or overdubs */
  LE_CLICK_REC_FIRST = 2, /* only during the DEFINING first-layer recording
                           * (incl. its count-in) */
  LE_CLICK_PLAY_REC = 3,  /* whenever the transport plays or records */
} le_click_mode;

/* The five architectural looper modes (B2a, D4/D10), mirrored in
 * le_snapshot.looper_mode. MULTI is today's behavior — independent per-track
 * loops, the whole engine as it exists before this series — and stays the
 * default. Sync/Band (primary-track sync + multiples/divisions, B3/B3b),
 * Free (independent per-track clocks, B2b), and Song (independent per-track
 * sections, B4) all have their full behavior as of this part; B2a itself was
 * only the field plus a content gate; the accepted content rules (slice 2)
 * engine_process.c) that guards switching it, with every value's audio path
 * staying MULTI behavior until its own part landed. This is a DIFFERENT axis
 * from InteractionMode (Dart-only: record/mute, what a track press does) —
 * the two never coexist under the same name (D10) and must not be
 * confused. */
typedef enum le_looper_mode {
  LE_LOOPER_MODE_MULTI = 0, /* default: independent per-track loops (today's
                             * behavior, unchanged by this part) */
  LE_LOOPER_MODE_SYNC = 1,  /* primary-track sync + multiples/divisions (B3) */
  /* Song (B4): a "section" IS a track (song-mode-spec.md §2 Q1) — up to
   * LE_MAX_TRACKS independent sections, each started/stopped directly via
   * its OWN track press (record/play/stop), exactly like every other mode's
   * per-track controls. Only one section records, overdubs or plays at a
   * time, as on the Looper X (#1077, #1323): a Play or a Record on a
   * stopped or empty section while another sounds waits for that section's
   * next lap edge, where the handoff stops it and starts the target from
   * its beginning (le_engine_play, le_engine_record); an overdub on the
   * sounding section is immediate. This supersedes the July spec's
   * "independently and immediately". A start from a held rig (a take, a
   * punch-in) starts only that section: Song keeps no unpark rule
   * (le_unpark_stopped). le_snapshot.song_last_section names the section
   * that sounded last. No separate section object, no advance gesture (the
   * plan's original `advanceSection` was explicitly dropped once the manual
   * research showed no such gesture exists on the Sheeran — see the spec's
   * six B1 answers). Structurally IDENTICAL to Free's transport (independent
   * lengths, no primary, no shared grid obligation): B4 reuses B2b's
   * per-track clock machinery outright by broadening every FREE-only gate to
   * also cover SONG (see free_clock's doc, engine_private.h) rather than
   * inventing a parallel mechanism. */
  LE_LOOPER_MODE_SONG = 2,
  /* Band (B3): the rhythm tracks (le_engine_set_rhythm_tracks) plus one
   * section at a time (#1323). A section is any other track; a Play or a
   * Record on one while another section sounds waits for that section's lap
   * end and lands on the shared loop's next top, in phase with it. A start
   * from a stopped rig resumes the rhythm tracks, not the other sections. */
  LE_LOOPER_MODE_BAND = 3,
  LE_LOOPER_MODE_FREE = 4,  /* independent per-track clocks (B2b) */
} le_looper_mode;

/* Why a looper-mode change is refused, or what it will do first — the answer
 * of le_engine_looper_mode_gate. Codes are >= 0 so they never collide with
 * the LE_ERR_* results that function can also return. */
typedef enum le_mode_gate {
  LE_MODE_GATE_OPEN = 0,      /* the change applies as posted */
  LE_MODE_GATE_CAPTURING = 1, /* a take or an overdub pass is being captured
                               * (or a count-in runs): finish it first */
  LE_MODE_GATE_QUEUED = 2,    /* an armed action has neither fired nor been
                               * cancelled: let it land or cancel it first */
  LE_MODE_GATE_SPANS = 3,     /* the recorded spans do not fit the target
                               * mode (see le_engine_looper_mode_gate) */
  LE_MODE_GATE_PLAYING = 4,   /* loops are playing: le_engine_set_looper_mode
                               * stops every playing track before switching */
} le_mode_gate;

/* MIDI clock sync state (#1228), mirrored in le_snapshot.clock_state.
 * INTERNAL: Segno's own tempo; incoming clock is ignored. With an external
 * source selected (le_engine_set_clock_sync): WAITING until six consecutive
 * valid pulse intervals arrive, then SYNCED; LOST when a Synced clock goes
 * silent for max(6 pulse periods, 250 ms) or its device goes away. Silence
 * after a received Stop reads WAITING, not LOST. */
typedef enum le_clock_state {
  LE_CLOCK_STATE_INTERNAL = 0,
  LE_CLOCK_STATE_WAITING = 1,
  LE_CLOCK_STATE_SYNCED = 2,
  LE_CLOCK_STATE_LOST = 3,
} le_clock_state;

/* What happens to the loops when an external clock is lost (#1228 D5): they
 * play on at its last tempo, or stop. Either way takes and overdubs end,
 * stopped, with everything recorded (playing on, one a press had ended already
 * plays), what was armed or counting in is cancelled, and a clock that comes
 * back starts nothing. */
typedef enum le_clock_loss_policy {
  LE_CLOCK_LOSS_KEEP_PLAYING = 0,
  LE_CLOCK_LOSS_STOP_LOOPS = 1,
} le_clock_loss_policy;

/* Atomic recording-start edits retain their distinct transient semantics. */
typedef enum le_record_start_edit_kind {
  LE_RECORD_START_COUNT_IN = 0,
  LE_RECORD_START_SOUND = 1,
  LE_RECORD_START_RESTORE = 2,
} le_record_start_edit_kind;

/* Supported count-in lengths are exactly 0, 1, 2 and 4 bars. */
#define LE_COUNT_IN_MAX_BARS 4

/* Maximum track length preset in bars (A6, D17;
 * le_engine_set_track_length_preset). 0 is AUTO, not a bar count. */
#define LE_LENGTH_PRESET_MAX_BARS 64

/* Classification of a cable-free loopback path used to auto-measure latency.
 * All of these capture the *digital* round-trip (output → OS mixer → capture);
 * they exclude DAC/ADC converter latency, so they under-report the true analog
 * round-trip. A physical loopback cable remains the only true analog measure. */
typedef enum le_loopback_kind {
  LE_LOOPBACK_NONE = 0,
  LE_LOOPBACK_BACKEND = 1,   /* device backend's built-in output loopback */
  LE_LOOPBACK_MONITOR = 2,  /* PulseAudio "Monitor of ..." source (Linux) */
  LE_LOOPBACK_VIRTUAL = 3,  /* named virtual driver (BlackHole, VB-Cable, ...) */
} le_loopback_kind;

/* Result of loopback detection. `device_name` is the capture device to open for
 * an auto-measurement (empty for the backend's built-in loopback, which the
 * duplex engine does not auto-route). */
typedef struct le_loopback_info {
  int32_t available; /* 0/1 */
  int32_t kind;      /* le_loopback_kind */
  char device_name[256];
} le_loopback_info;

/* Command codes posted into the engine's SPSC ring. */
typedef enum le_command_code {
  LE_CMD_NONE = 0,
  LE_CMD_RECORD = 2,    /* record / finalize-loop / toggle overdub */
  LE_CMD_STOP = 3,      /* halt playback (retain buffer) */
  LE_CMD_PLAY = 4,      /* resume playback */
  LE_CMD_CLEAR = 5,     /* erase the track, back to empty */
  LE_CMD_UNDO = 6,      /* remove the last overdub layer */
  LE_CMD_SET_VOLUME = 7,/* arg_f = 0..LE_MAX_GAIN */
  LE_CMD_SET_MUTE = 8,  /* arg_f = 0 (unmute) or 1 (mute) */
  /* ---- tempo grid (D6/D7). SET_TEMPO / SET_TIME_SIGNATURE / TAP_TEMPO are
   * REJECTED (no-op) while the tempo is locked: any track has content AND
   * there is a beat grid or a tempo the content used. */
  LE_CMD_SET_TEMPO = 9,  /* arg_f = bpm, clamped to 30..300; sets
                          * tempo_source = manual (last writer wins) */
  LE_CMD_SET_TIME_SIGNATURE = 10, /* arg_i = numerator, arg_f = denominator
                                   * (4 or 8); validated to the 17 supported
                                   * signatures (le_grid_signature_valid,
                                   * tempo_grid.h) — others are dropped */
  LE_CMD_TAP_TEMPO = 11, /* two taps set the tempo from their interval; sets
                          * tempo_source = tapped (last writer wins) */
  LE_CMD_SET_SYNC_TEMPO = 12, /* arg_f = 0/1: whether finalizing a defining
                               * loop establishes the loop<->grid relationship
                               * (bar count / tempo derivation — see
                               * le_engine_set_sync_tempo) */
  LE_CMD_SET_RECORD_OFFSET = 13, /* arg_i = round-trip latency in frames */
  LE_CMD_SET_INPUT_MASK = 14,    /* route a track's record sources (arg_f =
                                  * track, arg_i = input bitmask) */
  LE_CMD_SET_OUTPUT_MASK = 15,   /* route a track's playback destinations
                                  * (arg_f = track, arg_i = output bitmask) */
  LE_CMD_ARM = 16,    /* arg_i = track: arm a quantized record (fire at loop
                       * top). arg_f selects the trigger: 0 = grid/loop-top
                       * (quantize), 1 = input level (auto-record), 2 =
                       * the external clock (LE_ARM_CLOCK), 3 = a
                       * Song or Band Record waiting for the sounding
                       * section's end (#1323; le_engine_record). */
  LE_CMD_DISARM = 17, /* arg_i = track: cancel a pending quantized record
                       * (any trigger). */
  /* ---- click + count-in (A2, D5/D9). The click is its own routable source:
   * since slice 3b it sums into the channels of its output mask BEFORE the
   * output buses, so a destination's chain, level and mute, the master gain,
   * the limiter and metering all apply, and a performance capture contains it
   * when it is routed to the captured bus. None of these commands is
   * perf-logged, so stems and the offline master never contain it. */
  LE_CMD_SET_CLICK_MODE = 19, /* typed mode + revision; raw posts rejected. */
  LE_CMD_SET_LANE_FX = 20, /* set a lane chain entry's type (and reset its DSP
                            * state). arg_i = (channel << 16) | (lane << 8) |
                            * index, arg_f = le_fx_type. */
  LE_CMD_SET_LANE_FX_COUNT = 21, /* set a lane's active chain length.
                                  * arg_i = (channel << 16) | (lane << 8) |
                                  * count. */
  LE_CMD_SET_CLICK_OUTPUT = 22,  /* click output routing. trackmask arm:
                                  * channel unused, mask = output bitmask
                                  * (default 0 = no outputs). */
  LE_CMD_COMMIT_SESSION = 23,    /* session commit: base_frames and loop_beats;
                                  * publish grid with imported tracks stopped */
  LE_CMD_SET_CLICK_VOLUME = 24,  /* arg_f = 0..LE_MAX_GAIN (the click's ONLY
                                  * gain stage — master gain never applies). */
  LE_CMD_SET_RECORD_START = 25, /* typed pair + edit kind + callback receipt */
  /* ---- multi-lane recording (a track owns an array of lanes) ----
   * Each lane records one hardware input into its own clean mono buffer; all
   * lanes of a track share one transport and one undo span. Count activation
   * and these RT-concurrent lane edits go through the ring; control-side
   * preparation allocates before activation. Argument packing differs per
   * command so a 32-bit mask / a negative channel / a float volume each
   * round-trips exactly (see the lane setters). */
  LE_CMD_SET_LANE_INPUT = 26,  /* lane records this input channel (-1 = none).
                                * arg_f = channel*LE_MAX_LANES + lane,
                                * arg_i = input channel (or -1). */
  LE_CMD_SET_LANE_OUTPUT = 27, /* lane playback destinations.
                                * arg_f = channel*LE_MAX_LANES + lane,
                                * arg_i = output bitmask. */
  LE_CMD_SET_LANE_VOLUME = 28, /* lane playback gain.
                                * arg_i = channel*LE_MAX_LANES + lane,
                                * arg_f = 0..LE_MAX_GAIN. */
  LE_CMD_SET_LANE_MUTE = 29,   /* lane mute.
                                * arg_i = channel*LE_MAX_LANES + lane,
                                * arg_f = 0/1. */
  /* ---- per-input live monitor (one slot per hardware input) ----
   * Each hardware input has a SINGLE live-monitor chain: input-level enable gates
   * the whole input, then the input's live signal runs through its own effect
   * chain / routing / volume / mute. An empty chain is the clean (dry) path. Never
   * recorded, independent of all track state. The chain you monitor live is the
   * chain that is snapshot-copied onto a track lane when you record into it (a
   * clean monitor chain leaves the lane's own staged chain untouched). The
   * monitor commands are keyed by input only (no per-lane index): the FX commands
   * carry (input, index, type) in the typed `fx` arm (lane unused), the count in
   * `fxcount` (lane unused); output rides the `trackmask` arm (channel = input);
   * volume/mute use the generic { arg_i = input, arg_f = value } arm. */
  LE_CMD_SET_MONITOR_INPUT = 30, /* enable/disable a hardware input's monitor.
                                  * arg_i = input, arg_f = enabled (0/1). */
  LE_CMD_SET_MONITOR_INPUT_FX = 31, /* set the input's chain entry type (and reset
                                     * its DSP state). fx arm: channel = input,
                                     * index, type (lane unused). */
  LE_CMD_SET_MONITOR_INPUT_FX_COUNT = 32, /* set the input's active chain length.
                                           * fxcount arm: channel = input, count
                                           * (lane unused). */
  LE_CMD_SET_MONITOR_INPUT_OUTPUT = 33, /* input monitor playback destinations.
                                         * trackmask arm: channel = input, mask. */
  LE_CMD_SET_MONITOR_INPUT_VOLUME = 34, /* input monitor gain.
                                         * arg_i = input, arg_f = 0..LE_MAX_GAIN. */
  LE_CMD_SET_MONITOR_INPUT_MUTE = 35,   /* input monitor mute.
                                         * arg_i = input, arg_f = 0/1. */
  LE_CMD_SET_MASTER_GAIN = 36, /* global post-mix output gain. arg_f = 0..1. */
  LE_CMD_SET_OUTPUT_ENABLED = 37, /* structural output gate (preserves routes).
                                   * arg_i = output index, arg_f = enabled (0/1).
                                   * A disabled output is skipped in the mix
                                   * fan-out regardless of any lane/monitor mask
                                   * pointing at it; masks are untouched. */
  LE_CMD_DUB_SHADOW = 38, /* supply a shadow pool slot for per-pass overdub
                           * layer capture. lanei arm: channel, value = slot
                           * (lane unused). Lane buffers are allocated by the
                           * control thread before the push. */
  LE_CMD_UNDO_TO_EMPTY = 39,   /* undo past the base layer: track to EMPTY,
                                * len 0, master grid kept. arg_i = track. */
  LE_CMD_REDO_FROM_EMPTY = 40, /* reinstate an undone-to-empty track.
                                * `restore` arm: channel, len = restored
                                * length, anchor = the lap the take was
                                * played on (#854). The control thread
                                * already swapped a_live. */
  LE_CMD_RESTORE_CLEAR = 43,   /* undo of an undoable clear: reinstate a cleared
                                * track. `restore` arm. Distinct from REDO_FROM_
                                * EMPTY because it restores the pre-clear STATE
                                * (which may be STOPPED) and re-establishes the
                                * master grid a whole-rig clear reset — REDO_
                                * FROM_EMPTY only ever reads the clock. The
                                * control thread already swapped a_live. */

  /* ---- performance-recording capture (arm/disarm the RT taps) ----
   * Zero-payload commands: the control thread allocates the capture rings and
   * writes the frozen config (master.perf_master_out_ch / .perf_input_mask,
   * struct le_engine.perf, engine_private.h) directly into engine state BEFORE
   * pushing the command, then the ring's release/acquire ordering makes that
   * state visible to the audio thread once it pops — the same
   * control-allocates/publish pattern as le_post_dub_shadows and the FX delay
   * lines, so no payload is needed. */
  LE_CMD_PERF_ARM = 41,    /* begin publishing to the perf capture rings */
  LE_CMD_PERF_DISARM = 42, /* stop; control frees the rings after a quiescent
                            * handshake once the audio thread acks this */

  /* ---- track length presets (A6, D17) ----
   * A per-track DEFINING-recording length preset. A later track's length
   * follows the looper mode (le_effective_multiple, engine_private.h); this
   * preset governs the DEFINING (first/master) recording itself — before any base
   * loop length exists — and drives whether tempo, bar count, or both are
   * derived from it (see le_arm_length_preset_target / finalize_master,
   * engine_process.c). Values 0 (AUTO) or 1..LE_LENGTH_PRESET_MAX_BARS
   * (fixed N bars) round-trip identically; anything else is clamped by the
   * audio thread on apply, matching every other per-track setter. Inert on
   * an already-recorded track until it is re-recorded. */
  LE_CMD_SET_LENGTH_PRESET = 44, /* arg_i = channel, arg_f = bars (0 = AUTO,
                                  * 1..LE_LENGTH_PRESET_MAX_BARS = fixed). */

  /* ---- looper mode (B2a, D4) ----
   * The five-mode axis (le_looper_mode). LOCKED (silently rejected, no-op)
   * over capture, pending arms, playing takes or incompatible spans —
   * le_looper_mode_switch_blocked,
   * the audio-thread twin of le_engine_looper_mode_gate. See the looper-mode
   * section of the control API for the content rules. */
  LE_CMD_SET_LOOPER_MODE = 45, /* arg_i = le_looper_mode (0..4) */

  /* ---- primary track / Sync + Band (B3, D16/D18) ----
   * Designates track [arg_i] the "crowned" primary track for Sync/Band's
   * multiple-or-division sync (a_primary_track) — the explicit TIMING
   * HANDOFF. Accepted in ANY mode (the crown is a persistent per-session
   * designation per D18 — it simply has no effect outside Sync/Band). In
   * Sync/Band a track with a take becomes the shared loop, the playing tracks
   * stopped first (le_engine_crown_primary); ignored for an out-of-range
   * channel and while le_engine_timing_track_gate refuses it. There is no "un-crown"
   * command: the engine itself clears the designation when every track is
   * empty, and crowns the first completed take while nothing is crowned
   * (le_primary_reconcile, engine_process.c — the accepted-design rule
   * that supersedes D18's never-auto-assign reading). See
   * le_sync_quantize_active (engine_private.h) for how this gates Sync/Band's
   * finalize behavior. */
  LE_CMD_CROWN_PRIMARY = 46, /* arg_i = channel */

  /* One Shot: a per-track setting in every mode. Finishes the current
   * playback pass; explicit launch after automatic end starts at frame zero
   * without moving the shared musical clock. See le_engine_set_one_shot. */
  LE_CMD_SET_ONE_SHOT = 47, /* arg_i = channel, arg_f = 0/1 */

  /* ---- MIDI clock (Phase C, D15; #1228) ----
   * Not perf-logged, for the same reason as LE_CMD_SET_LOOPER_MODE above
   * (clock output is a routing/sync concern, not a captured audible source).
   * Code 48 is retired and not used again: receive is LE_CMD_SET_CLOCK_SYNC
   * (124), and sending is set per output without a command
   * (le_engine_set_clock_output). */

  /* ---- Track-stage chains (FX v3 part 1b) ----
   * The bus twins of the lane / monitor FX commands: type/count ride the ring
   * so the audio thread resets the entry's DSP state in lockstep, while
   * params and the enable flags are direct atomic stores (no command). They
   * reuse the typed `fx` / `fxcount` arms with the lane field unused. A
   * capture logs them as the lane commands' with lane -1 (SEG-362), and the
   * output-bus chains' (65, 66) as themselves. */
  LE_CMD_SET_TRACK_FX = 49, /* set a track's Track-stage chain entry type (and
                             * reset its DSP state). fx arm: channel, index,
                             * type (lane unused). */
  LE_CMD_SET_TRACK_FX_COUNT = 50, /* set a track's Track-stage active chain
                                   * length. fxcount arm: channel, count
                                   * (lane unused). */

  /* Arm the chromatic tuner on one hardware input, or -1 to disarm. arg_i =
   * channel. The gate is the contract, not an optimization: a disarmed tuner
   * runs no detection at all. Not perf-logged — the tuner changes no
   * output. (51 and 52 were the Master insert family, retired in slice 3b
   * when that insert became output bus 0's chain; the codes stay
   * unallocated so an old event log can never be misread.) */
  LE_CMD_SET_TUNER_INPUT = 53,

  /* 54 and 55 were the per-input conditioning stage (#697), removed when the
   * racks' HP/Gate effect took its place; the codes stay unallocated so an
   * old event log can never be misread. */

  /* Immediate finalize (#405): ends track arg_i's live RECORDING take NOW —
   * or does nothing. Unlike LE_CMD_RECORD, whose meaning depends on the state
   * it lands on (start / finalize / punch-in / punch-out), this command
   * re-checks its precondition on the audio thread and is a strict no-op
   * anywhere else, so a state change in the one-block window between
   * le_engine_finalize_take's control-side guards and the apply can never
   * turn it into a capture start or a punch-in/out. Pending Count-in members
   * use explicit cancellation instead. Not itself perf-logged (the resulting
   * LE_PLOG_RECORD_END is logged by the actual finalization). */
  LE_CMD_FINALIZE_TAKE = 56,
  /* Cancel a take in progress on arg_i (le_engine_undo while RECORDING): the
   * take is finalized at its captured length exactly as a press would end
   * it — grid, tempo derivation and loop span included — and the track then
   * reads EMPTY with that finalized content held for redo, which plays it
   * immediately (LE_CMD_REDO_FROM_EMPTY). LE_EVT_TAKE_CANCELLED carries the
   * finalized length back so the control thread can file the redo entry. */
  LE_CMD_CANCEL_TAKE = 57,
  /* Exact musical tempo restoration on a stopped rig. arg_i = tempo source,
   * arg_f = BPM (0 only with NONE). Rechecked by the callback. */
  LE_CMD_RESTORE_TEMPO = 58,
  /* One queued command updates a subset of tracks together. arg_i = track
   * bitmask, arg_f = 0/1; uses the same pass semantics as SET_ONE_SHOT. */
  LE_CMD_SET_ONE_SHOT_MASK = 59,
  /* Named bounded payload: all configured tracks' future length presets. */
  LE_CMD_SET_LENGTH_PRESETS = 61,
  /* Lane pan (accepted design, slice 3). lanef arm: channel, lane, value in
   * -1..1 (clamped). Placement of the lane's stereo pair across its first two
   * masked outputs, applied after the lane's chain: a unity-centre balance
   * law (see le_engine_set_lane_pan). Perf-logged like volume. */
  LE_CMD_SET_LANE_PAN = 62,
  /* Track solo. Generic arm: arg_i = channel, arg_f != 0 = soloed. While any
   * track is soloed, only soloed tracks route (mute is untouched and still
   * gates on its own). Perf-logged. */
  LE_CMD_SET_TRACK_SOLO = 63,
  /* Monitor pan. lanef arm: channel = input, value in -1..1. The monitor
   * mirror of LE_CMD_SET_LANE_PAN. Perf-logged. */
  LE_CMD_SET_MONITOR_INPUT_PAN = 64,
  LE_CMD_SET_MIX = 65, /* one bounded, atomic mix transaction */
  LE_CMD_RECORD_IMAGE = 66, /* RECORD/ARM plus its frozen input image */
  /* Output bus facts (slice 3b). lanef arm: channel = bus, value. Level
   * 0..1, mute/mono as 0/1 in value, balance -1..1. Perf-logged. */
  LE_CMD_SET_OUTPUT_LEVEL = 67,
  LE_CMD_SET_OUTPUT_MUTE = 68,
  LE_CMD_SET_OUTPUT_MONO = 69,
  LE_CMD_SET_OUTPUT_BALANCE = 70,
  /* Output bus chain entry type / active length: fx / fxcount arms with
   * channel = bus; bus 0's chain is what the app calls the Master insert. */
  LE_CMD_SET_OUTPUT_FX = 71,
  LE_CMD_SET_OUTPUT_FX_COUNT = 72,
  /* Cut all sound (accepted design): stops every audible recorded track and
   * the count-in, and clears every effect tail on every chain (lane, track,
   * monitor, output) while keeping their settings; the snapshot's
   * tail_reset_rev advances. Monitors keep their preferences: new live
   * input sounds again at once. Perf-logged. */
  LE_CMD_CUT_SOUND = 73,
  LE_CMD_SET_LANE_COUNT = 74, /* internal structural activation; callback-owned */
  /* All tracks recorded-mix chain entry type / active length (slice 3e): the
   * fx / fxcount arms with channel = 0 (there is one such chain). One shared
   * config; the audio thread runs it once per output bus over the recorded
   * contribution to that bus. */
  LE_CMD_SET_ALL_TRACKS_FX = 75,
  LE_CMD_SET_ALL_TRACKS_FX_COUNT = 76,

  /* Event codes (audio thread -> control thread, on the engine's evt_ring —
   * the reverse SPSC direction; numbered apart from the commands for clarity). */
  LE_EVT_LAYER_RETIRED = 100, /* a completed overdub-pass snapshot. evt arm:
                               * channel, slot, generation. */
  LE_EVT_TAKE_CANCELLED = 101, /* LE_CMD_CANCEL_TAKE landed: `restore`
                                * arm — channel, len = the finalized length
                                * the emptied track holds for redo (0:
                                * nothing was captured, nothing to redo),
                                * anchor = the take's lap (#854). */
  LE_EVT_HEARD_TAIL = 102, /* a capture pass on a lane holding a heard image
                            * ended (#1713 part 3): its tail is rendered.
                            * evt arm: channel, slot (the live slot at the
                            * end), generation (le_heard_pass.gen). */
  LE_EVT_FADE_RETIRED = 103, /* as LE_EVT_LAYER_RETIRED, for a pass that holds
                              * a punch-out's fade and nothing else: no undo
                              * step of its own (SEG-344). */
  LE_CMD_SET_FX_RECIPE = 77,
  LE_CMD_SET_RECORD_TIMING = 78, /* one complete timing vector and receipt */
  LE_CMD_STOP_RECORD_CONTROL = 79, /* cohort cancel or non-acquiring capture
                                    * finish. arg_f: 0 finish now, 1 arm the
                                    * grid end, 2 drop the arm; plus 4 for
                                    * le_engine_stop_record_park's park */
  LE_CMD_CANCEL_COUNT_IN = 80, /* only the shared launch cohort/grace */
  LE_CMD_FADE = 81, /* checked internal Fade request; never raw-posted */
  LE_CMD_RESET_TRANSFORMS = 82, /* internal material-import transform reset
                                 * (Fade and direction); never raw-posted */
  LE_CMD_REVERSE = 83, /* checked internal Reverse request; never raw-posted */

  /* Silence the live monitors of the inputs in the mask while the tuner is
   * armed (#1229). arg_i = the mask, bit c = input c. Owned by the tuner arm:
   * refused (stored as 0) while the tuner is disarmed, and cleared by every
   * LE_CMD_SET_TUNER_INPUT, so it can never outlive or follow a tuning. Not
   * perf-logged: it changes no recorded material, and a captured monitor stem
   * already records the silence that was heard. 84-131 belong to other
   * epics (the numbering ledger); 133-135 stay reserved for #1229. */
  LE_CMD_SET_TUNER_MUTE = 132,
  LE_CMD_SET_LENGTH = 84, /* checked internal length edit (#1168); never
                           * raw-posted */
  LE_CMD_SET_SPEED = 85, /* checked internal Speed request (#1179); never
                          * raw-posted */
  LE_CMD_TRANSPOSE = 86,        /* checked internal Transpose request (#1179) */
  LE_CMD_TRANSPOSE_BYPASS = 87, /* checked internal Transpose bypass */
  /* ---- backing player (#1200; 88-95 reserved for it, 93-95 unused). Typed
   * producers only (le_engine_backing_*): LOAD and STAGE_NEXT carry an owned
   * buffer pointer, so raw posts of any of these are refused. None is
   * perf-logged: the backing never reaches stems or the offline master. */
  LE_CMD_BACKING_LOAD = 88,       /* buffer + item token + play flag */
  LE_CMD_BACKING_STAGE_NEXT = 89, /* buffer (NULL clears) + item token */
  LE_CMD_BACKING_CLEAR = 90,      /* unload current and staged */
  LE_CMD_BACKING_TRANSPORT = 91,  /* arg_i = le_backing_transport_op */
  LE_CMD_BACKING_SEEK = 92,       /* arg_i = frame of the loaded buffer */
  /* ---- Library audition voice (#1178; 136-137 in the numbering ledger).
   * Typed producers only (le_engine_audition_*): START carries an owned
   * buffer pointer, so raw posts are refused. Never perf-logged. */
  LE_CMD_AUDITION_START = 136, /* buffer */
  LE_CMD_AUDITION_STOP = 137,
  /* ---- Latency path measurement (#1270 Part 2; 140-141). Typed producers
   * only (le_engine_measure_latency_path / le_engine_cancel_latency). */
  LE_CMD_MEASURE_LATENCY_PATH = 140, /* latency.output, .input, .amplitude,
                                      * .request */
  LE_CMD_CANCEL_LATENCY = 141,       /* latency.request */
  /* Clear tempo (#1653): back to no tempo (BPM 0, source NONE, no bar
   * grid). Typed producer only (le_engine_clear_tempo); the callback is a
   * no-op while le_tempo_locked or an external clock owns the tempo. */
  LE_CMD_CLEAR_TEMPO = 142,
  /* The heard image (#1713): installs planes le_engine_heard_attach copied
   * from a lane's live clean slot, if that slot is still live. lanei arm:
   * channel, lane, value = the slot. Typed producer only. */
  LE_CMD_HEARD_ATTACH = 144,
  /* The next mute of each of track arg_i's lanes, if it lands while the
   * track is stopped, spares the Post tail (#1773; le_engine_spare_tail).
   * Never perf-logged. */
  LE_CMD_SPARE_TAIL = 145,
  /* Read the master loop as twice (arg_i > 0) or half (arg_i < 0) its bars,
   * keeping the audio (#1936, le_engine_scale_loop_bars). Never logged. */
  LE_CMD_SCALE_LOOP_BARS = 146,
  /* Stop one track now, at the end of its pass, or faded out (SEG-201,
   * le_engine_stop_track_when). The LE_CMD_STOP it ends in is logged. */
  LE_CMD_STOP_TRACK = 147,
  LE_CMD_RENDER_FREEZE = 112, /* render recipe (#1202): the callback records
                               * every source's read law; never raw-posted */
  LE_CMD_BOUNCE = 113,         /* Bounce (#1202): installs a rendered result on
                                * the destination in one drain; checked,
                                * never raw-posted */
  LE_CMD_BOUNCE_RECOVER = 114, /* Bounce Undo/Redo (#1202): reinstalls the
                                * other side of a bounce; never raw-posted */
  /* MIDI clock sync (#1228; codes 124-131 are this epic's): one complete
   * vector {source port or -1, follow transport, loss policy} with a receipt
   * sequence. Rechecked by the callback (LE_ERR_SYNC_LOCKED). */
  LE_CMD_SET_CLOCK_SYNC = 124,
  LE_CMD_SET_FOLLOW_TEMPO = 120, /* checked internal Follow tempo setting
                                  * (#1179 Part 4a) */
  LE_CMD_SET_LOOP_QUANTIZE = 148, /* checked internal Quantize setting, and */
  LE_CMD_LOOP_QUANTIZE_BYPASS = 149, /* its "as played" switch (SEG-306) */
  LE_CMD_SET_PITCH_MODE = 121, /* checked internal Pitch setting (#1179 Part
                                * 4a-ii); 122-123 are held for #1179 */

  /* Instruments (#1197; the ledger assigns 96-111). Patch changes are not
   * commands: they ride the ordered note ring (le_engine_set_instrument). */
  LE_CMD_INSTRUMENT_RESET = 97, /* arg_i = slot: fade its voices out */
  LE_CMD_SET_NOTES_ROOM = 98, /* arg_i = the notes' time, ns a frame */
} le_command_code;

/* Per-lane / per-monitor-input effects: each lane (and each live monitor input)
 * carries an ordered chain of up to LE_FX_MAX entries, each with a type and
 * up to LE_FX_PARAMS normalized (0..1) parameters. The chain is non-destructive (the
 * recording is ALWAYS dry; effects color playback only) and every active entry
 * applies in chain order. The cap exists only so the audio thread reads a
 * fixed-size, allocation-free array — it is not a CPU limit: the audio path
 * iterates the ACTIVE count, and the per-slot DSP heap (delay rings, the
 * octaver's vocoder buffers) is allocated lazily on first use, so an unused
 * slot costs nothing but its place in the struct.
 *
 * Raised from 8 to 64 in slice 3f. The accepted FX design builds a chain out
 * of RACKS — named groups of pedals — and one factory rack is about six, so
 * eight slots held roughly one rack where the design shows ten. Sixty-four
 * holds ten full racks.
 *
 * The per-buffer snapshots live in engine-owned scratch rather than growing
 * the callback stack. Recipe commands carry retained prepared pointers, so
 * raising this ceiling does not enlarge each command-ring entry. */
#define LE_FX_MAX 64
/* Raised from 4 to 32 for the Looper X kinds (#887 part 4): each kind carries
 * its generic module's whole parameter set, and the four-band EQ alone has
 * fourteen. A type uses the first le_fx_param_count(type) of them; the audio
 * thread's per-buffer snapshot, the wet-cache key and the offline renders copy
 * only those, so the width costs memory, not per-buffer work. */
#define LE_FX_PARAMS 32

/* Built-in effect types. Designed so a hosted VST3/CLAP plugin can later slot
 * in as just another type. Each type reads only the first le_fx_param_count(type)
 * of its entry's LE_FX_PARAMS normalized values (none for an unknown code):
 *   DRIVE:   p0 = drive amount, p1 = output level
 *   FILTER:  p0 = cutoff, p1 = resonance        (resonant low-pass)
 *   DELAY:   p0 = time, p1 = feedback, p2 = wet mix
 *   TREMOLO: p0 = rate, p1 = depth
 *   OCTAVER: p0 = shift (0 = -2 oct, .5 = unison, 1 = +2 oct), p1 = tone,
 *            p2 = mix, p3 = mode (< .5 = phase vocoder, >= .5 = PSOLA), p4 =
 *            formants (< .5 = held where they are, >= .5 = moved with the
 *            pitch; the phase vocoder only, since PSOLA's grains hold them)
 *   ECHO:    p0 = time, p1 = feedback, p2 = mix  (tape-style, damped repeats)
 *   REVERB:  p0 = size, p1 = damping, p2 = mix   (Schroeder room tail; a mono
 *            input yields a decorrelated stereo tail spread across the first two
 *            output channels of the lane/monitor mask) */
typedef enum le_fx_type {
  LE_FX_NONE = 0,
  LE_FX_DRIVE = 1,
  LE_FX_FILTER = 2,
  LE_FX_DELAY = 3,
  LE_FX_TREMOLO = 4,
  LE_FX_OCTAVER = 5,
  LE_FX_ECHO = 6,
  LE_FX_REVERB = 7,
  /* A hosted VST3/CLAP plugin. Unlike the built-ins this row carries no fixed
   * params and no DSP state in le_fx_state — its `process` forwards to a plugin
   * host owned by an le_plugin_slot, loaded on the control thread (see
   * le_engine_set_lane_plugin). An LE_FX_PLUGIN entry whose slot is not yet
   * published (or is being torn down) renders dry passthrough. */
  LE_FX_PLUGIN = 8,
  /* The Looper X kinds (#887 part 4 on): one type per kind, carrying the
   * generic module's whole parameter set; a rack variant exposes a subset.
   *
   * EQ: p0 low cut, p1 low gain, p2 low frequency, p3 low Q, p4 low-mid
   * gain, p5 low-mid frequency, p6 low-mid Q, p7 high-mid gain, p8 high-mid
   * frequency, p9 high-mid Q, p10 high gain, p11 high frequency, p12 high Q,
   * p13 high cut, p14 layout (shelves, cuts or bells), p15 the Dub Rack's
   * Mid Freq, which is not heard (its writer sets p7 with it). The Looper
   * X's EQ: in series a 12 dB/octave high-pass, the low band, two bells, the
   * high band and a 12 dB/octave low-pass. The layout sets whether the outer bands are
   * shelves or bells and whether the cuts run. A changed band crossfades
   * onto its new design. */
  LE_FX_EQ = 9,
  /* COMPRESSOR: p0 threshold (0 to -60 dB), p1 ratio (1 to 100 : 1), p2
   * attack (0.1 to 300 ms), p3 release (10 to 4000 ms), p4 make-up (the
   * Looper X's 0 to 30 dB control, which applies 0 to 21.08 dB). The Looper
   * X's compressor: the louder channel's level drives a 15 dB soft knee. */
  LE_FX_COMPRESSOR = 10,
  /* TRANSIENT: p0 attack, p1 attack length, p2 sustain, each 0 to 100 % with
   * 50 % neutral. The Looper X's transient shaper: boosts or cuts a sound's
   * onset (attack, over the attack length) and its decay (sustain) from the
   * difference of two envelope pairs. */
  LE_FX_TRANSIENT = 11,
  /* HP_GATE: p0 high-pass (the Looper X's 1 to 1000 Hz control,
   * 12 dB/octave), p1 gate threshold (-120 to 0 dB), p2 gate release (the
   * time to fall 20 dB, 1 to 3000 ms), p3 gate detector (0.5 to 100 ms, off
   * at its lowest). The Looper X's high-pass and gate; the gate keys on the
   * high-passed signal. */
  LE_FX_HP_GATE = 12,
  /* DOUBLER: p0 mix, p1 separation (0 to 100 %). The Looper X's doubler
   * (SEG-130): a copy of the input at randomly moving delays, added to the
   * dry signal. The mix spreads the delays, from all near 0 to evenly up to
   * the longest; the separation sets the longest, 1 to 101 ms. Not
   * wet-cached (free-running). */
  LE_FX_DOUBLER = 13,
  /* CHORUS: p0 rate, p1 depth, p2 mix (0 to 100 %). One triangle-modulated
   * voice per channel about 1.9 ms, low-passed, mixed with the dry signal.
   * Not wet-cached (free-running). */
  LE_FX_CHORUS = 14,
  /* WAH: p0 pedal (0 to 100 %). The Looper X's wah (SEG-130), from heel to
   * toe; the pedal glides to a new position. No latency. */
  LE_FX_WAH = 15,
  /* OVERDRIVE: p0 drive, p1 tone (0 to 100 %), p2 level (0 to +12 dB). The
   * Looper X's Overdrive, a Tube Screamer kind of pedal, matched to its
   * output (SEG-120): the Guitar and Ed's racks' OvDrive at 0 dB, the Lo-Fi
   * Rack's Distort at +4.08 dB. No latency. */
  LE_FX_OVERDRIVE = 16,
  /* DISTORTION: p0 drive, p1 tone (0 to 100 %). An amp simulator: an
   * asymmetric curve, then the 4x12" cabinet; fit to the Phase 0 amp
   * captures (#891). No factory rack builds it since #1737 and #1743;
   * chains saved with it keep it. */
  LE_FX_DISTORTION = 17,
  /* VINYL: p0 drive, p1 frequency (50 to 5000 Hz), p2 noise, p3 noise tone.
   * The Looper X's vinyl (SEG-130, SEG-206): above the frequency it adds a
   * rectified copy of the input, then a noise bed, a limiter and half the
   * level. Segno takes out the DC offset the pedal's carries, with a 5 Hz
   * high-pass, and glides the drive and the frequency to a new setting (a
   * full sweep in 250 ms). No latency. Not wet-cached while the noise is up. */
  LE_FX_VINYL = 18,
  /* DEGRADE: p0 frequency (500 to 50000 Hz), p1 filter, p2 mix. The Looper
   * X's degrade (SEG-130): the input held at the frequency, anti-aliased,
   * low-passed, mixed with the dry signal. No latency at 44.1 and 48 kHz;
   * at 96 kHz it runs at 48 kHz between half-bands and adds 7 frames. Not
   * wet-cached while it holds. */
  LE_FX_DEGRADE = 19,
  /* LPF: p0 cutoff (20 to 20000 Hz), p1 resonance, p2 the depth of an LFO
   * over the cutoff, p3 its rate (a choice of 16 note values), p4 whether
   * the rate is the note or p5 (a choice of 2: note, time), p5 the sweeps a
   * second (0.05 to 30 Hz) on a cycle of its own. A resonant 24 dB/octave
   * low-pass. */
  LE_FX_LPF = 20,
  /* SPRING: p0 time (the Looper X's 1 to 10 s, in whole seconds), p1 mix.
   * The Guitar Rack's Spring, matched to the Looper X's captures (SEG-122),
   * with the rack's Low Cut and Width. Its lines are the slot's
   * two rings. Drains its tail on bypass. */
  LE_FX_SPRING = 21,
  /* DUB_VERB: p0 decay (the Looper X's 0.45 to 144 s display), p1 volume (a
   * partial crossfade: at 100 % the dry and the wet are equal power). The
   * ROOM_VERB kernel at the Dub Rack's Dub-Verb settings, matched to the
   * Looper X's captures (SEG-131). Its lines are the slot's two rings;
   * below 32 kHz they outgrow them and it passes the input through.
   * Drains its tail on bypass. */
  LE_FX_DUB_VERB = 22,
  /* AMB_VERB: p0 decay (as DUB_VERB's), p1 volume (as DUB_VERB's),
   * p2 Amb-Dub Mix, which the kernel does not read: it mixes the Dub Rack's
   * parallel paths (LE_FX_RACK_DUB_PATH). The ROOM_VERB kernel at the Dub
   * Rack's Amb-Verb settings (early reflections of a large studio), matched
   * to the Looper X's captures (SEG-131). Its lines are the slot's two
   * rings, as DUB_VERB's. Drains its tail on bypass. */
  LE_FX_AMB_VERB = 23,
  /* WHAMMY: p0 pedal (0..100 %), p1 range (a choice: -12 or +12
   * semitones). The Guitar Rack's Whammy, matching the Looper X sample for
   * sample: one octave voice a side, fully wet, the pitch moving with the
   * pedal from 20 % up, exponentially, to the whole range at 100 %. */
  LE_FX_WHAMMY = 24,
  /* PUMPER: p0 rate (a choice of 11 note values: Bar, 1/2, 1/2T, 1/4, 1/4T,
   * 1/8, 1/8T, 1/16, 1/16T, 1/32, 1/32T), p1 depth. A ducking envelope on
   * the beat, one per note value at the song tempo (120 BPM with none), of
   * the Rhythmic Rack's measured shape: a dip of 6, 20 and 40 dB at 30, 70
   * and 100 % depth that recovers by three quarters of the period (#891).
   * p2 is whether the rate is the note or p3 (a choice of 2: note, time),
   * p3 the ducks a second (0.05 to 30 Hz) on a cycle of its own.
   * Locked to the beat, so a lane holding one is never printed. */
  LE_FX_PUMPER = 25,
  /* SLICER: p0 pattern (a choice of 20, in the Looper X's order: AABB,
   * ABCC, AACD, ABC_, A_C_, A_CC, A___C___, ABcccc, AAccdd, AB__dd, AA__dd,
   * ABC<, AB_<, AA_<, A_B_C<, AB<<, <<<<, and AABB with three fades),
   * p1 step (a choice of 9 note values: 1/4, 1/4T, 1/8, 1/8T, 1/16, 1/16T,
   * 1/32, 1/32T, 1/64), p2 mix. Plays the pattern on the beat: a capital letter
   * is a step and a lower-case one half a step; a letter's first slice is
   * the live input and each repeat replays it from its start; _ silences a
   * step, or half a step in a pattern with a lower-case letter; < plays the
   * step before backwards. From one slice to the next the output crossfades
   * over 4 ms from the boundary, and the mix is the slices at m (2 - m) and
   * the dry at 1 - m^2 (#891, #1447). p3 is whether the step is the note or
   * p4 (a choice of 2: note, time), p4 a step's length (10 to 990 ms) on a
   * cycle of its own. Locked to the beat, so a lane holding one is never
   * printed. */
  LE_FX_SLICER = 26,
  /* MODE_DELAY: p0 time (a choice of 20 note values: 1/32, 1/16T, 1/32D,
   * 1/16, 1/8T, 1/16D, 1/8, 1/4T, 1/8D, 1/4, 2/4T, 1/4D, 2/4, 5/8, 3/4, 7/8,
   * 4/4, 5/4, 6/4, 8/4), p1 feedback, p2 mix, p3 mode (a choice of 14:
   * DIGI, DIGI L/R, DIGI GRV, DAMPED, DAMPED L/R, DAMPED GRV, RESO LO,
   * RES LO L/R, RES LO GRV, RESO HI, RES HI L/R, RES HI GRV, then the Drum
   * Rack's delay and the Dub Rack's), p4 the Drum's Freq, p5-p8 the Dub's
   * Damp, L/R Ratio, Reso and Res-Freq, p9 whether the time is the note or
   * p10 (a choice of 2: note, time), p10 the time in ms (1 to 1000). The
   * Looper X's delay, matched to
   * the #891 captures (SEG-121), at the song tempo on a 1 s line (a longer note value halves until it fits, as on
   * the Looper X). On the song's tempo, so a lane holding one is never
   * printed. */
  LE_FX_MODE_DELAY = 27,
  /* DUAL_OCTAVER: p0 high mode (a choice of 2: off, on), p1 Octave 1 level,
   * p2 mix, p3 Octave 2 level. The Looper X's Dual Octaver, sample for
   * sample (SEG-207): Octave 1 one octave down (off) or up (on), Octave 2
   * two octaves down or up, the right side reading at the left's delays, the
   * mix an equal-power crossfade. The levels and the mix glide to a new setting
   * over an eighth of a second; high mode switches at once. */
  LE_FX_DUAL_OCTAVER = 28,
  /* AMP_CAB: p0 drive, p1 bass, p2 treble, p3 modern, p4 cabinet (a choice
   * of 12: D.I., BRIT, 1x8", 1x12", 2x10", 2x12", 4x10", 4x12", 1x15",
   * BASS, 4x10", RADIO), p5 voicing (a choice of 2: AMP, STUDIO). The
   * Looper X's amp simulator with its own cabinets, matched to its output
   * (SEG-120): AMP is the Guitar and Ed's racks' Amp, STUDIO the Studio
   * Rack's Dist (the drive alone, on the D.I.; Modern unread). The
   * first 4x10" plays the 2x12", as on the Looper X. Mono: the pair's
   * average in, both sides out. No latency. */
  LE_FX_AMP_CAB = 29,
  /* MOD: p0 rate, p1 depth, p2 mix, p3 mode (a choice of 4: CHORUS, PHASER,
   * FLANGER, Tremolo). The Looper X's Mod pedal, each mode matching it
   * (SEG-124): a chorus, a four-stage phaser, a flanger with feedback and a
   * square tremolo. Mix does nothing on the Tremolo. A mode change
   * crossfades over 1024 frames. */
  LE_FX_MOD = 30,
  /* ROOM_VERB: p0 length (the Looper X's 0.45 to 144 s display), p1 mix,
   * p2 room (a choice of 19: HALL, STADIUM, ROOM, BOX, then the Drum
   * Rack's 15 ER rooms BOOTH, CLUB, ROOM, SMALL CHAMBER, Med CHAMBER,
   * LARGE CHAMBER, SMALL STUDIO, LARGE STUDIO, SCORING STAGE, PHILHARMONIC,
   * CONCERT HALL, CHURCH, OPERA HOUSE, VINTAGE 1, VINTAGE 2), p3 bright,
   * p4 lo/hi, p5 tail/ER, p6 density. The Looper X's Reverb, matched to its captures
   * (SEG-122), with each rack's knob mapping: the four modes load the racks' Rev Mode
   * table and read Bright (the High Cut); the ER rooms read Lo/Hi (the low
   * and high cuts and the decay corners), Tail/ER and Density, their Mix
   * over half the reverb's (its dry is 0.706 at 100 %). Its lines are the
   * slot's two rings. Drains its tail on bypass. */
  LE_FX_ROOM_VERB = 31,
  /* SMART_TUNE: p0 speed (1 to 1000 ms), p1 scale root (a choice of 12, C
   * to B), p2 scale type (a choice of 14: Major, Minor, Harm Min, Melo Min,
   * Dorian, Phrygian, Lydian, Mixo, Locrian, Chromatic, Penta, Maj Triad,
   * Min Triad, Root), p3 reference (420 to 460 Hz), p4 tracking (a choice
   * of 5: Unworried, Default, Selective, Picky, Blind), p5 audio type (a
   * choice of 5: Very Low, Low, Mid, High, Very High), which also sets the
   * latency it adds. The Vocal Tuner's
   * Smart Tune, matching the Looper X sample for sample: a voiced input
   * retuned to the nearest note of the scale, fully wet, both sides the
   * same. Switching it off and on keeps what the Looper X keeps. */
  LE_FX_SMART_TUNE = 32,
  /* STUDIO_PITCH: p0 shift (-12 to +12 semitones, in the Looper X's steps of
   * 0.1), p1 mix. The Studio Rack's Pitch Shift, matching the Looper X
   * sample for sample: the WHAMMY's octave voice a side, the shift gliding
   * to its setting over 125 ms, the mix an equal-power crossfade. The
   * formants move with the pitch. */
  LE_FX_STUDIO_PITCH = 33,
  /* VOCAL_PITCH: p0 shift (-12 to +12 semitones), p1 mix. The Vocal Rack's
   * Pitch Shift, matching the Looper X sample for sample: a read head moving
   * at the shift's rate along 40 ms of sound, splicing a whole number of
   * tracked periods away. The formants move with the pitch. */
  LE_FX_VOCAL_PITCH = 34,
  /* HARMONIZER: p0 mode (a choice of 2: Auto, Scale), p1 key (a choice of
   * 12, A to G#), p2 scale (a choice of 9: major, minor, harmonic minor,
   * melodic minor, dorian, phrygian, lydian, mixolydian, locrian), p3
   * stereo (a choice of 2: off, on), p4 lead level and p5 harmony level
   * (-200 to 6 dB), p6 to p11 the harmonies' equaliser (low, mid and high,
   * each a gain of -12 to 12 dB and a frequency). Then seven a voice, p12
   * to p18 and p19 to p25: off or on, its interval in Scale (a choice of
   * 14, an octave up to an octave down), how many chord notes away it sings
   * in Auto (a choice of 7, 3 up to 3 down), level (-60 to 6 dB), gender,
   * pan (-100 to 100 %) and delay (a choice of 23 note values at the song
   * tempo, off to a bar). p26 is where Auto finds its chord (a choice of 5:
   * device inputs 1 to 4, before any effect, or the notes held on MIDI).
   * p27 to p30 are the voices' delays in time, two a voice: whether the
   * delay is the note or the time (a choice of 2: note, time), and the time
   * (0 to 2000 ms, played in whole ms).
   * The Vocal Tuner Rack's Harmonizer (SEG-85): one or two voices sung with
   * the input, in a key or on a chord. It follows the sung note, which the
   * Looper X stops doing shortly after the effect loads; the rest matches
   * it sample for sample. Auto starts on A major and keeps the last chord
   * through silence and once the notes are let go. */
  LE_FX_HARMONIZER = 35,
  /* VOLUME: p0 level (-12 to 12 dB). A plain gain, the same on both sides:
   * a preset's own volume, as a pedal (SEG-285). */
  LE_FX_VOLUME = 36,
} le_fx_type;

/* ---- Built-in effect parameter descriptors (#1378) ----
 *
 * What each built-in's normalized parameters mean, from the same table the
 * effect's kernel is pinned against (test_fx_param_descriptors_match_kernels).
 * Static data: any thread, no engine handle. The text a surface shows is
 * formatted from these in the app's own language; `key` is the stable name
 * it localizes by. */

#define LE_FX_PARAM_KEY_CHARS 24 /* parameter key, NUL-terminated */

/* The unit a parameter's value is shown in. */
typedef enum le_fx_param_unit {
  LE_FX_UNIT_PERCENT = 0,   /* 0..100 */
  LE_FX_UNIT_MS = 1,        /* milliseconds */
  LE_FX_UNIT_HZ = 2,        /* hertz */
  LE_FX_UNIT_SEMITONES = 3, /* a pitch interval */
  LE_FX_UNIT_TIMES = 4,     /* a gain factor, "x" */
  LE_FX_UNIT_CHOICE = 5,    /* named positions; the value is the position */
  LE_FX_UNIT_DB = 6,        /* decibels */
  LE_FX_UNIT_Q = 7,         /* a filter's Q, a plain number */
  LE_FX_UNIT_RATIO = 8,     /* a compression ratio, "n : 1" */
  LE_FX_UNIT_SECONDS = 9,   /* seconds */
} le_fx_param_unit;

/* How a parameter's value follows its normalized setting v in 0..1. */
typedef enum le_fx_param_curve {
  LE_FX_CURVE_LINEAR = 0,      /* at_min + (at_max - at_min) * v */
  LE_FX_CURVE_EXPONENTIAL = 1, /* at_min * (at_max / at_min) ^ v */
  /* 1 / (1 / at_min + (1 / at_max - 1 / at_min) * v): the reciprocal is
   * linear (the Looper X compressor's ratio, 1 / (1 - v / 1.0101)). */
  LE_FX_CURVE_RECIPROCAL = 2,
  /* (v + at_min) / (1 - v), at most at_max: the Looper X's reverb time
   * display (0.45 s at 0, 144 s near 1). */
  LE_FX_CURVE_REVERB_TIME = 3,
  /* at_max + 60 log10 v, at least at_min: the decibels of a level that
   * follows the cube of its setting (the Harmonizer's). */
  LE_FX_CURVE_CUBE_DB = 4,
} le_fx_param_curve;

/* Bit flags for le_fx_param_desc.flags. */
typedef enum le_fx_param_flags {
  /* The effect is off (the identity) at setting 0 (an EQ's low cut) or at
   * setting 1 (its high cut, the low-pass filter's cutoff); a surface reads
   * the setting there as Off. */
  LE_FX_PARAM_OFF_AT_MIN = 1 << 1,
  LE_FX_PARAM_OFF_AT_MAX = 1 << 2,
} le_fx_param_flags;

/* One built-in parameter. `steps` is 0 for a continuous parameter, otherwise
 * the number of positions a control snaps it to: position k of n stands for
 * setting k / (n - 1) and the value at that setting. The kernel reads a
 * LE_FX_UNIT_CHOICE parameter at its nearest position and every other one as
 * set, so a setting between positions plays as set. `def` is the setting a
 * freshly engaged effect starts at (le_fx_defaults). */
typedef struct le_fx_param_desc {
  char key[LE_FX_PARAM_KEY_CHARS];
  int32_t unit;  /* le_fx_param_unit */
  int32_t steps;
  float at_min;  /* value at setting 0 */
  float at_max;  /* value at setting 1 */
  int32_t curve; /* le_fx_param_curve */
  float def;
  uint32_t flags; /* le_fx_param_flags */
} le_fx_param_desc;

/* The number of parameters built-in [type] uses (0 for LE_FX_NONE and
 * LE_FX_PLUGIN, whose parameters come from le_plugin_param_info_at), or
 * LE_ERR_INVALID for an unknown type. */
LE_EXPORT int32_t le_fx_param_count(int32_t type);

/* Fills *out with parameter [param] (0..count-1) of built-in [type]. Returns
 * LE_OK, or LE_ERR_INVALID for a NULL `out`, an unknown type or a parameter
 * out of range. */
LE_EXPORT int32_t le_fx_param_info(int32_t type, int32_t param,
                                   le_fx_param_desc* out);

/* A hardware audio device discovered by enumeration (le_enumerate_*).
 *
 * `id` is an opaque, backend-specific token suitable for pinning a device via
 * le_config.playback_device_id / capture_device_id. On every string-id backend
 * (CoreAudio, ALSA, PulseAudio, sndio) it is the device's native id string; it
 * round-trips byte-for-byte back into le_config. `name` is the human-readable
 * label; `is_default` marks the system default for that direction. */
typedef struct le_device_info {
  char id[256];
  char name[256];
  int32_t is_default;      /* 0/1 */
  /* The device's channel count in the direction it was enumerated in: a
   * capture device fills input_channels, a playback device output_channels,
   * and the other stays 0 — a playback device reports what it can play and
   * never the other way round.
   * 0 = UNKNOWN, not "no channels": a device that cannot answer keeps it, and
   * a count is omitted rather than printed as a zero. */
  int32_t input_channels;
  int32_t output_channels;
} le_device_info;

/* Requested device configuration. Any channel field set to 0 uses the device
 * default; counts are clamped to LE_MAX_CHANNELS. */
typedef struct le_config {
  int32_t sample_rate;
  int32_t buffer_frames;
  int32_t max_loop_frames; /* per-track buffer cap; 0 => default (8 min @ sr) */
  int32_t use_loopback_capture; /* 1 = capture from a detected loopback device */
  int32_t input_channels;  /* hardware capture channels (0 => device default) */
  int32_t output_channels; /* hardware playback channels (0 => device default) */
  /* Pin a specific device by id (an `id` from le_enumerate_*). An empty string
   * opens the system default (the unchanged behaviour). use_loopback_capture
   * overrides capture_device_id when a loopback device is detected. */
  char playback_device_id[256];
  char capture_device_id[256];
  /* le_engine_reopen only: 1 refuses a reopen that would clear the loops
   * (another negotiated sample rate or loop cap) with LE_ERR_WOULD_CLEAR,
   * leaving the material untouched and stopped. 0 clears as le_engine_start
   * does. le_engine_start ignores it. */
  int32_t keep_material;
} le_config;

/* Maximum number of simultaneous looper tracks (two banks of four). */
#define LE_MAX_TRACKS 8
/* Instrument slots (#1197): each a synthesized stereo source (SEG-109 P1). */
#define LE_MAX_INSTRUMENTS 8
/* The source index space every input-keyed route, monitor and mix entry uses
 * (#1197): sources [0, LE_MAX_CHANNELS) are device input channels, and
 * LE_INSTRUMENT_SOURCE_BASE + k is instrument slot k. The index never depends
 * on the interface's channel count. Physical-only stages (loopback exclusion,
 * clip detection, capture trim, the tuner) cover device
 * channels only. */
#define LE_INSTRUMENT_SOURCE_BASE LE_MAX_CHANNELS
#define LE_MAX_SOURCES (LE_MAX_CHANNELS + LE_MAX_INSTRUMENTS)

/* Default and fixed-track recording choices: 0 immediately, 1 loop start,
 * 2 bar, 3 half, 4 quarter, 5 eighth, 6 sixteenth. Track -1 inherits. */
typedef struct le_record_timing_settings {
  int32_t default_timing;
  int32_t remembered_division;
  int32_t track_timing[LE_MAX_TRACKS];
  uint32_t edit_mask; /* bit 0 default, bits 1..8 track intentions */
} le_record_timing_settings;



/* Lanes a single track may own: one lane per hardware input it records. A lane
 * is the fundamental recordable unit — one clean mono buffer fed by one input —
 * and a track owns up to this many, all sharing one transport and undo span.
 * Lane buffers are allocated lazily (only recorded/counted lanes), so the
 * worst-case LE_MAX_TRACKS * LE_MAX_LANES does not inflate idle memory. */
#define LE_MAX_LANES 8

/* Sources the live-monitor path covers, [0, LE_MAX_MONITORED_INPUTS).
 * Bounds the per-input monitor array (le_engine_set_monitor_input and friends)
 * and the per-input capture rings beside it.
 *
 * Every hardware input the engine can open can be monitored (accepted
 * design, slice 3: an 18-input interface monitors channel 18 exactly as
 * well as channel 1), and so can every instrument source (#1197), so this
 * is LE_MAX_SOURCES. It stays a distinct name from LE_MAX_LANES, which
 * bounds a different thing (lanes per track), and the monitor arrays are
 * sized by it, never by the lane ceiling. Each le_monitor_input is about
 * 3.3 KB, so 40 of them cost ~132 KB. */
#define LE_MAX_MONITORED_INPUTS LE_MAX_SOURCES

/* Output destinations (accepted design, slice 3b): output bus k is the
 * hardware pair (2k, 2k + 1); the last bus of an odd-count device is its one
 * channel. Every source's output mask still says which channels it reaches;
 * a bus is what those channels share downstream: one effect chain over the
 * sum of everything routed there (live inputs, loops, click), then its
 * level, Stereo/Mono, balance and mute. See le_engine_set_output_level. */
#define LE_MAX_OUTPUT_BUSES (LE_MAX_CHANNELS / 2)

typedef struct le_output_fx_snapshot {
  int32_t count, chain_enabled;
  int32_t type[LE_FX_MAX], enabled[LE_FX_MAX];
  float params[LE_FX_MAX][LE_FX_PARAMS];
} le_output_fx_snapshot;

/* ---- Input clip ("HOT") detector (input clip, S2) ---- *
 * Always on, no parameters, RAW path: LE_CLIP_RUN or more CONSECUTIVE samples
 * at |s| >= LE_CLIP_LEVEL on a non-loopback input latch that input's bit in
 * le_snapshot.input_clip_mask, held for LE_CLIP_HOLD_MS past the last detected
 * run (a persisting rail keeps refreshing the hold). The run requirement is
 * the point: a one-or-two-sample full-scale transient is music, while a flat
 * run at the rail is the clamp signature of an overdriven ADC. Detection reads
 * the RAW device buffer, so a clipped input flags HOT whatever the input's
 * effects then do to it. */
#define LE_CLIP_LEVEL 0.999f
#define LE_CLIP_RUN 4
#define LE_CLIP_HOLD_MS 1500

/* Ceiling for a per-lane / per-monitor channel volume. 2.0 is +6.02 dB, so the
 * UI can boost a quiet take/input up to +6 dB rather than only attenuate from
 * unity (1.0 = 0 dB). The output limiter downstream still guards the bus. */
#define LE_MAX_GAIN 2.0f

/* Ceiling for a chain entry's own level (le_engine_set_*_fx_channels). 4.0 is
 * +12.04 dB: room for a rack level at the top of the Looper X's Master Vol
 * range, -12..+12 dB. */
#define LE_FX_LEVEL_MAX 4.0f

/* Ceiling of le_engine_set_input_trim's linear capture gain: +12 dB. The
 * accepted range is -24..+12 dB in half-decibel steps; the floor is 0. */
#define LE_MAX_INPUT_TRIM 3.98107170553f

/* One user-visible mix edit. Masks address only the supplied entries; all
 * values are finite and bounded. Lane index = track * LE_MAX_LANES + lane.
 * The caller supplies a nonzero revision, published only after the entire
 * edit applies. The engine copies this POD into one command, never retains
 * the caller's pointer. No state changes on validation/queue refusal. */
typedef struct le_mix_settings {
  uint32_t revision;
  uint32_t track_gain_mask;
  float track_gain[LE_MAX_TRACKS]; /* after whole-track Pre, before Post */
  uint64_t lane_mask, image_mask;
  uint64_t monitor_mask; /* bit s: source s (#1197: instruments are 32-39) */
  uint32_t trim_mask, solo_mask, solo_values; /* trim: device channels only */
  float lane_gain[LE_MAX_TRACKS * LE_MAX_LANES];
  float lane_pan[LE_MAX_TRACKS * LE_MAX_LANES];
  /* Source image is separate from live lane gain and track pan offset. */
  float image_gain[LE_MAX_TRACKS * LE_MAX_LANES];
  float image_pan[LE_MAX_TRACKS * LE_MAX_LANES];
  float monitor_gain[LE_MAX_SOURCES], monitor_pan[LE_MAX_SOURCES];
  float input_trim[LE_MAX_CHANNELS];
  uint32_t output_mask, output_muted, output_mono;
  float output_level[LE_MAX_OUTPUT_BUSES], output_balance[LE_MAX_OUTPUT_BUSES];
  /* Future capture assignments and playback routes share this publication.
   * Source guards include pair edits even when no assignment changes. */
  uint64_t routing_input_mask, routing_output_mask;
  uint32_t lane_count_mask, source_track_mask;
  int32_t lane_input[LE_MAX_TRACKS * LE_MAX_LANES];
  uint32_t lane_output[LE_MAX_TRACKS * LE_MAX_LANES];
  int32_t lane_count[LE_MAX_TRACKS];
} le_mix_settings;

typedef struct le_engine le_engine;

/* One bounded command; enqueue is not application. The full snapshot carries
 * the coherent applied tuple and its even receipt revision/result. */
LE_EXPORT int32_t le_engine_set_record_timing_settings(
    le_engine* engine, const le_record_timing_settings* settings);

typedef struct le_plugin_slot le_plugin_slot;

/* Where a recipe entry sits in a rack (le_fx_recipe.rack), as bits: a rack's
 * first entry has LE_FX_RACK_FIRST, its last LE_FX_RACK_LAST, a one-entry
 * rack both, and an entry inside a rack or in none, neither.
 *
 * A rack's input choice (its FIRST entry's) and output side (the output
 * choice, placement and level of its LAST entry) are the rack's own: the
 * engine applies them before the first entry and after the last whatever
 * those entries are (a passthrough, a plugin, or bypassed), while any entry
 * of the rack is on, fading with the enable ramp. With every entry off, or
 * the chain off, the rack passes its input through untouched, except that a
 * tail still draining out of one of its entries keeps the rack's output side
 * it was heard with. Every other entry's channel handling stays its own and
 * applies around its effect, as before.
 *
 * LE_FX_RACK_DUB_PATH and LE_FX_RACK_AMB_PATH (at most one per entry) put an
 * entry on one of the Dub Rack's two parallel paths (#1430). A run of
 * entries that carry a path bit, inside one rack, is a parallel section:
 * both paths start from the pair the section is handed, each runs its own
 * entries in chain order, and the section hands on A(m) times the Amb path
 * plus D(m) times the Dub path, with D(m) = min(1, (2m)^2) and A(m) = 1 up
 * to m = 0.5, 1 - (2m - 1)^2 above. m is the section's AMB_VERB's Amb-Dub
 * Mix (p2), or that parameter's default when the section has none. The
 * boost the two dry signals add (A + D - 1 of the input) follows the rack's
 * on/off fade, so a rack with every entry off still passes its input
 * through untouched. Path entries outside any rack still form a section,
 * with the boost in full (there is no rack fade to follow); segno sets the
 * bits only inside racks. */
typedef enum le_fx_rack_edge {
  LE_FX_RACK_FIRST = 1,
  LE_FX_RACK_LAST = 2,
  LE_FX_RACK_DUB_PATH = 4,
  LE_FX_RACK_AMB_PATH = 8,
} le_fx_rack_edge;

/* Complete structural recipe, copied before admission. Hosted pointers must
 * belong to this chain or have been prepared by this engine. [pre_count]
 * splits a lane's or a whole track's chain (le_engine_set_lane_fx_count),
 * and an input's (#1741): the monitor plays the whole chain, and a take
 * records its first [pre_count] entries as its heard image, the rest being
 * the take's lane's to run live. An input chain no recipe split records
 * whole. The All tracks and output chains take 0. */
typedef struct le_fx_recipe {
  int32_t count, pre_count, enabled;
  int32_t type[LE_FX_MAX], slot_enabled[LE_FX_MAX];
  float params[LE_FX_MAX][LE_FX_PARAMS];
  int32_t input_mode[LE_FX_MAX], output_mode[LE_FX_MAX];
  float placement[LE_FX_MAX], level[LE_FX_MAX];
  le_plugin_slot* plugin[LE_FX_MAX];
  int32_t rack[LE_FX_MAX]; /* le_fx_rack_edge bits */
  /* Each entry's stable identity (#887 part 4), 0 for none. A publish
   * resets a slot's DSP state only when the entry there is a different one
   * (another identity, another type, or 0), so an edit that keeps an entry
   * where it was, such as a parameter change, leaves its tail sounding. */
  uint64_t instance[LE_FX_MAX];
} le_fx_recipe;

typedef enum le_fx_owner {
  LE_FX_OWNER_LANE = 0,
  LE_FX_OWNER_TRACK = 1,
  LE_FX_OWNER_MONITOR = 2,
  LE_FX_OWNER_ALL_TRACKS = 3,
  LE_FX_OWNER_OUTPUT = 4,
} le_fx_owner;

/* Structural changes publish in one callback command. A pending structural
 * edit fences granular writes to that chain until publication. Refusal leaves
 * the active recipe and prepared-plugin ownership unchanged. */
LE_EXPORT int32_t le_engine_set_fx_recipe(le_engine* engine, int32_t owner,
    int32_t channel, int32_t lane, uint32_t revision, const le_fx_recipe* recipe);
LE_EXPORT uint32_t le_engine_fx_recipe_revision(le_engine* engine, int32_t owner,
    int32_t channel, int32_t lane);
LE_EXPORT int32_t le_engine_prepare_plugin(le_engine* engine,
    const char* plugin_id, le_plugin_slot** out_slot);
LE_EXPORT int32_t le_engine_discard_prepared_plugin(le_engine* engine,
    le_plugin_slot* slot);
LE_EXPORT int32_t le_engine_prepare_plugin_param(le_engine* engine,
    le_plugin_slot* slot, uint32_t param_id, double value);

/* Source context frozen at the accepted record/arm gesture. The image is
 * applied only when capture starts, including count-in/signal/grid starts.
 * Cancelling an arm drops it without changing existing lane playback.
 * gain is source balance (0..1); pan is source position (-1..1). Live lane
 * level and track pan offset remain independent throughout an arm.
 * image_revision survives short takes and finalization until reconfigure. */
typedef struct le_record_image {
  uint32_t revision, lane_mask;
  float gain[LE_MAX_LANES], pan[LE_MAX_LANES];
  /* Optional per-lane recipes frozen with this arm. The producer copies the
   * array during this call; the caller retains its own memory. */
  uint32_t fx_lane_mask;
  /* Lanes whose take records its heard image (#1713): the output of the
   * input chain the lane records, captured beside the clean take and played
   * back instead of re-running that chain (le_engine_set_lane_source). Bit l
   * for lane l; read only when the arm starts a fresh take on an EMPTY
   * track. A lane outside the mask records clean only. An overdub on a take
   * keeps capturing into whatever image the take has; one without an image
   * gets one from le_engine_heard_attach. In what was the padding before
   * lane_fx, so the struct (and le_track, which holds one) keeps its size. */
  uint32_t heard_mask;
  const le_fx_recipe* lane_fx;
} le_record_image;



/* Number of points in the loop visualization buffer (le_engine_read_visual):
 * one peak per loop position, spanning exactly one master loop. */
#define LE_VIZ_POINTS 512

/* Per-lane state published via le_engine_get_lane: one recordable input lane of
 * a track. A lane records exactly one hardware input (input_channel, -1 = none)
 * into its own clean mono buffer and plays back to the outputs in output_mask,
 * scaled by volume and gated by muted. length_frames is the lane's recorded
 * length (all lanes of a track share the same length via the one transport). */
typedef struct le_lane_snapshot {
  int32_t input_channel; /* hardware input this lane records (-1 = none) */
  uint32_t output_mask;  /* bitmask of output channels this lane plays to */
  float volume;          /* 0..LE_MAX_GAIN */
  int32_t muted;         /* 0/1 */
  int32_t length_frames; /* frames captured into this lane's buffer */
  float rms;             /* 0..1 */
  float peak;            /* 0..1 */
  /* Trailing (#595): 0/1 — this lane captured audio that is still live or
   * restorable (clear-restore shadow / redo stack). THE per-lane "holds
   * content" signal: length_frames is track-shared (the write head publishes
   * the same growing length onto every active lane), so it cannot answer
   * whether a specific lane's slot is safe to reclaim. Drops to 0 only once
   * nothing on the lane can come back. */
  int32_t recoverable;
  /* Trailing (accepted design, slice 3): the lane's pan, -1 (left) .. 1
   * (right), 0 centre — see le_engine_set_lane_pan. */
  float pan;
  /* Trailing (#1713): 0/1, the live slot holds a heard image (the input
   * chain's output captured while the take recorded); and the lane's source,
   * LE_LANE_SOURCE_HEARD or LE_LANE_SOURCE_CLEAN (le_engine_set_lane_source).
   * The lane plays its image while both say so. */
  int32_t heard;
  int32_t source;
} le_lane_snapshot;

/* Per-track state published in le_snapshot.tracks.
 *
 * A track is a multi-lane container: it owns the transport (state, multiple,
 * undo/redo depth) and up to lane_count lanes. The volume/muted/length/
 * input_mask/output_mask/rms/peak fields mirror lane 0 for backward
 * compatibility (a track always has at least one lane); per-lane state is read
 * with le_engine_get_lane. */
/* One coherent Fade image. Lifetime/generation bind an install to the engine
 * configuration and recorded material that were observed by the caller. */
typedef struct le_fade_image {
  float amount, target, full_travel_seconds;
  uint64_t lifetime, generation;
} le_fade_image;

/* What le_track_snapshot.transport_wait says (SEG-201). */
typedef enum le_track_transport_wait {
  LE_TRACK_WAIT_NONE = 0,
  LE_TRACK_WAIT_START = 1, /* a Play waits for the loop's next top */
  LE_TRACK_WAIT_END = 2,   /* a stop waits for the end of the pass */
  LE_TRACK_WAIT_FADE = 3,  /* a stop fades the track out */
} le_track_transport_wait;

/* The note values Quantize moves notes to, coarse to fine (SEG-306). */
typedef enum le_quantize_note {
  LE_QUANTIZE_OFF = 0,
  LE_QUANTIZE_QUARTER = 1,
  LE_QUANTIZE_EIGHTH = 2,
  LE_QUANTIZE_EIGHTH_TRIPLET = 3,
  LE_QUANTIZE_SIXTEENTH = 4,
  LE_QUANTIZE_SIXTEENTH_TRIPLET = 5,
} le_quantize_note;

/* What a track with Quantize sounds. */
typedef enum le_loop_quantize_state {
  LE_LOOP_QUANTIZE_AS_PLAYED = 0, /* off, bypassed, or no beat to move to */
  LE_LOOP_QUANTIZE_PREPARING = 1, /* its corrected copy is still to come */
  LE_LOOP_QUANTIZE_CORRECTED = 2,
} le_loop_quantize_state;

typedef struct le_track_snapshot {
  le_fade_image fade;
  uint64_t fade_revision;
  int32_t state;         /* le_track_state */
  float volume;          /* lane 0 volume, 0..LE_MAX_GAIN */
  int32_t muted;         /* lane 0 mute, 0/1 */
  int32_t length_frames; /* frames captured (== multiple * master length) */
  int32_t multiple;      /* track length in whole base loops (>= 1) */
  int32_t undo_depth;    /* available undo steps (overdub layers). A track
                          * cleared via le_engine_clear_undoable reads 0 here
                          * even though its erased take's layers are still held:
                          * they are not peelable until the restore point above
                          * them is undone. See clear_restore. */
  int32_t clear_restore; /* 1 when the next le_engine_undo restores a cleared
                          * take rather than peeling a layer — i.e. "undo would
                          * do something" on a track whose undo_depth is 0. */
  int32_t redo_depth;    /* available redo steps */
  float rms;             /* lane 0 RMS, 0..1 */
  float peak;            /* the track's meter peak, 0..1 (SEG-114: held
                          * and falling, see output_peak) */
  uint32_t input_mask;   /* lane 0 input as a bitmask (1 << input_channel, or 0
                          * when lane 0 records no input) */
  uint32_t output_mask;  /* lane 0 output mask */
  int32_t lane_count;    /* number of active lanes (1..LE_MAX_LANES) */
  int32_t layer_in_flight; /* 0/1: an overdub undo layer is still being
                            * captured/drained (punch tail window). Session
                            * capture waits this out before exporting. */
  int32_t pending;         /* 0/1: a quantized/signal arm is waiting to fire */
  /* Trailing (A6, D17): the DEFINING-recording length preset — 0 = AUTO,
   * 1..LE_LENGTH_PRESET_MAX_BARS = fixed N bars. Inert on a track that
   * already has content; applies to the next defining recording only. See
   * le_engine_set_track_length_preset. */
  int32_t length_preset_bars;
  /* Trailing (B3, D16): 0 = this track's length is an ordinary multiple of
   * the base loop (see `multiple` above — the common case in every mode,
   * including Sync/Band multiples). 2 = this track is a SYNC DIVISION:
   * it plays a repeating half slice of the primary track's length,
   * phase-locked to the primary's loop top (`multiple` reads 1, inertly, for
   * a division track). Only ever nonzero in Sync/Band mode on a non-primary
   * track. See le_sync_quantize_active (engine_private.h) for how it's set. */
  int32_t sync_divisor;
  /* Trailing (B4, One Shot): 0/1, default 0. Live in every mode; see
   * le_engine_set_one_shot for playback and relaunch semantics. */
  int32_t one_shot;
  /* Trailing (#819): the monotonic per-track id of the currently-SETTLED take
   * — the take the RECORD_END that last finalized this track logged, published
   * from le_track.a_settled_take_id. 0 means the track never finalized a take
   * in this session (still empty, or only ever held pre-arm content with no id
   * yet). The performance-capture pipeline writes it onto the disarm manifest's
   * lane-0 entry as `takeId`, and the offline renderer (perf_render.c) matches
   * it against the RECORD_END payloads to anchor the settled image by identity
   * rather than by "first RECORD_END on the channel". */
  int32_t settled_take_id;
  /* Trailing (accepted design, slice 1): this track's OWN playhead in frames
   * within its own length — a multiple's segment offset, a Sync division's
   * folded phase and a Free/Song track's private clock are all already
   * applied, so `position_frames / length_frames` is the track's progress
   * without the reader re-deriving the mode's position rule. It is the read
   * index of the block's LAST frame (so one behind master_position_frames,
   * which is advanced after each frame); while RECORDING it is the write
   * head instead (frames captured so far). 0 for an empty or never-played
   * track. Published once per block beside the level. */
  int32_t position_frames;
  /* Trailing (accepted design, slice 1): what the arm reported by `pending`
   * waits for — 0 = the quantize grid (next loop top / subdivision), 1 = a
   * signal at the recording input (Sound start), 2 = the external clock
   * (Record pressed on an empty track while it is not Synced, #1228 Part 5:
   * the take begins on the downbeat of its next Start or Continue, or with
   * Follow Play/Stop off as soon as it is Synced), 3 = a Song or Band Record
   * waiting for the sounding section's end (#1323); -1 while nothing is
   * pending. The stage names
   * the boundary from this rather than guessing from the settings. */
  int32_t pending_trigger;
  /* ---- per-track record timing and decay overrides (accepted design,
   * slice 2b; trailing). What the engine holds, so a surface and a session
   * capture read the setting back rather than what was last sent. */
  int32_t quantize_override; /* -1 inherit, 0 forced off, 1 forced on
                              * (record timing vector) */
  int32_t quantize_div_override; /* -1 inherit, else le_grid_div
                                  * (record timing vector) */
  float overdub_feedback_override; /* negative = inherit, else 0..1
                                    * (le_engine_set_track_overdub_feedback) */
  /* Trailing (accepted design, slice 3): the Mixer's per-track facts. */
  int32_t solo; /* 0/1 — le_engine_set_track_solo; independent of muted */
  /* Absolute stereo peaks AFTER volume, pan and track FX, BEFORE output
   * routing/downmix and the master bus. Values may exceed unity (clipping
   * headroom); never clamped to 1. A mono destination folds the pair later
   * and need not equal either meter. Meter peaks (SEG-114, see
   * output_peak): once no enabled route is audible they fall to 0. */
  float peak_l;
  float peak_r;
  uint32_t image_revision; /* last image applied at capture start */
  int32_t pending_launch; /* 0 none, 1 Record, 2 Play, 3 Overdub: shared Count-in */
  /* A just-committed member can still be canceled in the next command drain.
   * This is cancellation authority, not pending membership or fresh admission. */
  int32_t count_in_cancel_grace;
  /* Trailing (#1162, Reverse): 0 forward, 1 reversed — the callback-owned
   * read direction of the track's recorded material, published with every
   * accepted le_engine_toggle_reverse / le_engine_install_reverse and reset to
   * forward with the material (Clear, Undo to empty, a new capture, import).
   * A performance transform, not an audio edit: never in the undo history. */
  int32_t reversed;
  /* Trailing (#1164): how many overdub layers le_engine_peel can still remove
   * — the LAYER entries above the newest history entry that is neither an
   * overdub nor a peel. Published under undo_depth's gates, so an EMPTY track
   * reads 0 here too. The host derives its layer count from this: PEEL
   * entries keep undo_depth constant while a layer disappears. */
  int32_t peel_depth;
  /* Trailing (#1179): the track's effective read rate x1000 (source frames
   * per song frame; 500 at 1/2x Speed, 8000 at 8x), so the host shows the
   * derived pitch and progress without re-deriving them. position_frames
   * moves at this rate. */
  int32_t head_rate_milli;
  /* Trailing (#1179 Part 3a): the stored Transpose pitch (-12..12) and the
   * pitch actually sounding — 0 while its render is pending, refused or
   * bypassed, so a host never claims a pitch the mix is not playing. */
  int32_t transpose_st;
  int32_t transpose_effective_st;
  /* Trailing (#1168): how many Undo or Redo taps on this track's length edits
   * did nothing where the tap's own result could not say so, counted since
   * the engine was created and never reset: a tap posted as LE_OK that the
   * callback then refused (the rig changed in between), or taps queued behind
   * an overdub that stopped at a length edit, which only an explicit tap
   * undoes. A refusal returned to the tap itself is not counted: its caller
   * reports that result, so one tap raises one notice. The host reports each
   * increase, so a tap that did nothing is never silent. */
  uint32_t length_history_refusals;
  /* Free first takes on this track whose close snapped to the take's own
   * beat (SEG-226), counted since the engine was configured and never reset:
   * the host says each increase once. */
  uint32_t take_snaps;
  /* Trailing (#1179 Part 4a): this track's Follow tempo override (-1
   * inherits le_snapshot.follow_tempo, 0 keeps its recorded speed, 1 follows
   * the song tempo). */
  int32_t follow_override;
  /* Trailing (#1179 Part 4a-ii): this track's Pitch override (-1 inherits
   * le_snapshot.pitch_follows_speed, 0 Unchanged, 1 Follows speed), and the
   * pitch the tempo retime puts on what it sounds now, in cents: 0 at its
   * own span, while the pitch bridge keeps its pitch until the stretch
   * render lands (#1675) and once that render plays (within the 0.5 %
   * tolerance, about 9 cents), the varispeed's shift with Follows speed.
   * Speed and Transpose are not included. */
  int32_t pitch_override;
  int32_t pitch_effective_cents;
  /* Trailing (#1179 Part 4b): the shared-clock length this track's take was
   * laid down against once a retime moved the clock (0: the clock in force).
   * A Session saves it so a recall reads every take at its own ratio. */
  int32_t span_frames;
  /* Trailing (#854): the take's as-played anchor — the master lap, counted
   * from the rig's lap 0 and reduced modulo `multiple`, that the take's
   * first lap plays on. A take of one base loop, a Sync division and an
   * EMPTY track read 0. Kept through Stop-all, a reopen and undo-restore; a
   * Session saves it and gives it back with le_engine_import_anchor. */
  int32_t anchor_lap;
  /* Trailing (#1707): where the edit the next Undo on this track takes back
   * stands in the engine's history order — a take's layer, a Peel, a length
   * edit, a Bounce or a Clear restore point, numbered as it was filed, and
   * numbered again when a Redo files it back. 0 with no undo entry. Larger
   * means newer, across every track, so the host can tell whether this
   * track's Undo would take back something newer than a given edit. */
  int32_t history_seq;
  /* Trailing (#1936): the take in flight while RECORDING, 0 otherwise.
   * capture_frames counts the frames captured since the press (a take over a
   * master counts from its own start, not from the master's phase).
   * capture_target_frames is where the take ends by itself: a length preset
   * armed on a defining take, a fixed multiple of the master loop, or one loop
   * for a Sync or Band primary recorded again; 0 when
   * nothing ends it but a press (Auto, Sync, a free take). Published once per
   * block beside position_frames. */
  int32_t capture_frames;
  int32_t capture_target_frames;
  /* Trailing (#1936): how many of the track's LE_VIZ_POINTS waveform buckets
   * hold the take in flight while RECORDING, 0 otherwise. A defining take
   * fills them from the left: they span its target, or without one what is
   * captured so far, the take compressing as it grows. Over a master all of
   * them hold it, each frame at its place in the loop (SEG-202): they span
   * the target, which the take wraps at, or without one 1, 2, 4 or 8 loops
   * from the loop top, as many as the take has reached. When the take closes,
   * its shape is mapped onto the finished loop. */
  int32_t capture_viz_points;
  /* Trailing (SEG-201): the start or the stop that waits on this track (a
   * le_track_transport_wait), and how much of the wait has gone, 0..1. The
   * progress stays below 1: the wait ends by landing. A Song or Band section
   * waiting for another one is le_snapshot's song_queued_track, and a stop
   * waiting for its capture's end reads as that armed end (`pending`). */
  int32_t transport_wait;
  float transport_wait_progress;
  /* Trailing (SEG-306): this track's Quantize note value (-1 inherits
   * le_snapshot.loop_quantize and its amount, else a le_quantize_note), its
   * amount in percent, and whether what sounds is corrected (a
   * le_loop_quantize_state). */
  int32_t loop_quantize;
  int32_t loop_quantize_amount;
  int32_t loop_quantize_state;
  /* The frames until it lands, 0 with none: for a stop of the whole rig, to
   * the end of the pass that stop plays out, on whichever track that is. */
  int32_t transport_wait_frames;
} le_track_snapshot;

/* ===================== Audio-callback telemetry (#722) =====================
 *
 * The audio callback measuring its OWN lateness. Until this existed nothing on
 * the miniaudio backends (Linux/macOS) counted a missed deadline, so the
 * appliance could not tell a callback that ran long from one that ran fine. Observation only — no
 * audio behaviour depends on any of it.
 *
 * WHAT IS MEASURED, and where: the device backend's data callback wraps
 * le_engine_process between two monotonic clock reads (engine_miniaudio.c), so a
 * duration here is what the DEVICE's callback thread actually spent, and an
 * entry-to-entry gap is what the DEVICE actually experienced.
 *
 * THE UNIT IS A PERIOD SERVICE, NOT A CALLBACK. miniaudio's duplex loop does not
 * hand the engine one period per callback: it delivers min(capture, playback)
 * chunks, split further by the converter's stack buffer and by short readi()
 * returns, so one hardware period is typically serviced by k back-to-back
 * callbacks. Neither obvious per-callback deadline survives that:
 *
 *   - judging every callback against a FULL period under-reports badly (a
 *     callback doing a k-th of the work gets k times the deadline it needs, so a
 *     struggling device reads "all clear");
 *   - judging it against its own frames/rate over-reports just as badly, because
 *     le_engine_process has a fixed per-block cost — the command drain, the
 *     per-lane and per-monitor snapshot loops, the metering publish — that does
 *     NOT shrink with the block. A 16-frame tail block would be given 166 us for
 *     overhead a 64-frame block absorbs inside 666 us, and would land in the
 *     over-budget bucket every single time on perfectly healthy hardware.
 *
 * So consecutive callbacks are summed until they cover at least one nominal
 * period, and THAT total is judged against the frames it actually covered. The
 * fixed overhead is amortised over a real period by construction, which is also
 * the true deadline: the work for one period must fit inside one period. calls
 * stays as raw context (how many callbacks made up those services).
 *
 * budget_us is the nominal period deadline, buffer_frames / sample_rate — a
 * constant for the device session, and what the gap detector is measured
 * against.
 *
 * TWO WINDOWS, because the bug being hunted (#722: clicks ONLY while a
 * performance capture is armed) is a comparison, not an absolute: `session`
 * accumulates for the whole device session (reset per configure/start, exactly
 * like xrun_count), `armed` is reset by every le_perf_arm and so covers only
 * the armed window. "Unarmed" is read as the difference of the counts; the two
 * maxima are reported separately because a maximum cannot be subtracted.
 *
 * ON HEALTHY HARDWARE EVERY JUDGED FIELD READS ZERO: late_periods, gap_events,
 * max_gap_us and xruns are all 0, and the histogram sits in the low buckets.
 * That is a deliberate design constraint — an instrument that cries wolf on a
 * working rig is worse than no instrument, because the bench then chases it. */

/* Duration-histogram resolution. Bucket i counts period services whose total
 * duration fell in [i/8, (i+1)/8) of the deadline for the frames they covered;
 * the last bucket is the open-ended ">= 7/8" danger zone and therefore also
 * holds every over-budget service (which `late_periods` counts exactly). A
 * histogram distinguishes "one huge stall" from "many marginal ones" — the two
 * have completely different causes. */
#define LE_CB_BUCKETS 8

/* Dropout classes counted per window. The three ALSA ones come from the direct
 * ALSA duplex path (miniaudio's -EPIPE recoveries and the playback-slip resync);
 * OVERLOAD is a device driver's own overload notification, which no backend in
 * this build reports. */
typedef enum le_xrun_kind {
  LE_XRUN_PLAYBACK_UNDERRUN = 0, /* writei() -EPIPE: the card ran out of audio */
  LE_XRUN_CAPTURE_OVERRUN = 1,   /* readi()  -EPIPE: we did not read in time */
  LE_XRUN_PLAYBACK_RESYNC = 2,   /* the slipped-playback drop+prepare resync */
  LE_XRUN_BACKEND_OVERLOAD = 3,  /* a driver overload notification */
} le_xrun_kind;

/* How many le_xrun_kind values there are — the per-window tally array width.
 * A macro rather than a trailing enum member so the enum stays free of a
 * sentinel that is not a kind (it crosses the FFI boundary as a Dart enum). */
#define LE_XRUN_KINDS 4

/* One accumulation window of callback telemetry. Every counter is monotonic
 * within its window and is only ever cleared by the event that owns the window
 * (a fresh configure/start for the session window; le_perf_arm for the armed
 * one). Counts are 64-bit throughout — a 32-bit histogram bucket at ~1500
 * callbacks/second wraps inside a month, and this has to stay readable on an
 * appliance that has been up since the last OTA. Durations are microseconds: a
 * nanosecond figure would overflow uint32 after 4.3 s and nothing here is finer
 * than a microsecond anyway. */
typedef struct le_cb_window_snapshot {
  uint64_t calls;   /* device callbacks observed — raw context, never judged */
  uint64_t periods; /* period services completed (see the note above) */
  /* Services whose summed duration exceeded the deadline for the frames they
   * covered: the engine did not finish a period's work inside a period. THE
   * number to read — this is what a dropout is made of. */
  uint64_t late_periods;
  /* Entry-to-entry gaps longer than 1.5 NOMINAL PERIODS: the DERIVED
   * "the callback did not come back on time" signal, and the only one
   * available on CoreAudio, where miniaudio exposes nothing.
   *
   * WHAT IT CAN AND CANNOT DISTINGUISH. An entry-to-entry span contains the
   * previous callback's OWN duration, so a gap event says the callback stream
   * stalled — not whose fault it was. Two different causes reach it:
   *   - the device starved us: we returned promptly and it still came back
   *     late. Then `late_periods` stays flat and this moves alone, which is the
   *     reading the bench table is built on;
   *   - WE ran long: any single callback taking more than 1.5 nominal periods
   *     forces a gap event on the next entry by arithmetic alone. So this is
   *     NOT independent of `late_periods` — a badly overloaded engine moves
   *     both, and the pair moving together means "we were slow", not "two
   *     separate problems". (A merely late period service is not enough: the
   *     threshold is per-callback spacing, and a service is often several
   *     callbacks. It takes one callback past 1.5 periods.)
   * Read the two TOGETHER, never this one alone.
   *
   * Measured against the nominal period and NOT against the last block's
   * budget: on the split duplex loop the callbacks for one period arrive in a
   * burst and are then followed by a normal ~one-period wait, so a threshold
   * scaled to a sub-period block would fire at every single period boundary on
   * completely healthy hardware.
   *
   * NOT double-counted against `xruns`: an ALSA -EPIPE recovery also stalls the
   * loop, so a gap arriving within a few periods of a counted recovery is
   * suppressed. One physical dropout is counted once, under one name, and
   * max_gap_us is never pinned by a recovery stall — while a genuine stall
   * later in the session still registers. The suppressor excuses BACKEND
   * recoveries only; it does not excuse our own overrun, which is why the
   * coupling above is real and documented rather than filtered away. A device
   * reroute or a system audio interruption breaks the timeline instead of
   * producing a gap, so switching the default device mid-session reads 0. */
  uint64_t gap_events;
  uint32_t max_us;     /* worst period-service duration seen */
  uint32_t mean_us;    /* mean period-service duration over `periods` */
  uint32_t max_gap_us; /* worst counted gap (0 when none exceeded) */
  uint64_t buckets[LE_CB_BUCKETS]; /* service histogram; see LE_CB_BUCKETS */
  /* Real backend dropouts, indexed by le_xrun_kind: the per-class breakdown of
   * the flat xrun_count on le_snapshot.
   *
   * Over the session window these sum to xrun_count for every kind THIS BUILD
   * KNOWS — which is every kind any shipping backend produces (ALSA passes
   * 0/1/2), so the sum holds today. It is not an invariant for
   * all time: a dropout reported with a kind outside le_xrun_kind increments
   * xrun_count but lands in no bucket, deliberately, because the headline
   * number's job is "a real dropout happened" and an unclassifiable one still
   * happened. Folding it into an existing bucket instead would corrupt the
   * breakdown; dropping it entirely would under-report reality. */
  uint64_t xruns[LE_XRUN_KINDS];
  /* Services longer than the effects budget's share of their deadline (77 %,
   * kFxBudgetShare in fx_cost.dart): what the admission model promises never
   * happens (#1515). Every late period is one of these too. */
  uint64_t over_share_periods;
} le_cb_window_snapshot;

/* The whole instrument, read through le_engine_get_callback_telemetry.
 *
 * Deliberately NOT part of le_snapshot. These counters move on every audio
 * callback, and le_snapshot is projected at render rate into a value object
 * whose equality drives the app's rebuild dedupe — carrying them there would
 * make every projection unequal to the last and rebuild an idle rig
 * continuously, which is CPU pressure invented by the instrument that exists to
 * find CPU pressure. This is a pull for a bench or a diagnostics screen, and it
 * has no side effects (unlike le_engine_get_snapshot, which also drains the
 * engine's event ring). */
typedef struct le_callback_telemetry {
  /* The nominal period deadline in microseconds: buffer_frames / sample_rate.
   * 0 = no device has been opened, which is also the "inert" state in which
   * nothing at all is accumulated. */
  uint32_t budget_us;
  le_cb_window_snapshot session; /* since the device started */
  le_cb_window_snapshot armed;   /* since the most recent le_perf_arm */
} le_callback_telemetry;

/* ---- Effects on more than one core (#1515) ----
 *
 * Worker threads that run the monitor chains beside the audio callback, in
 * every period, with no added latency: the callback releases the period's
 * jobs (one monitor input's whole chain each), claims them alongside the
 * workers, and waits until every one is done before it mixes them in. The
 * output is bit-identical with or without workers. A late worker is waited
 * for, never played dry. Set with le_engine_set_fx_workers; read with
 * le_engine_get_fx_workers_telemetry. */
#define LE_FX_WORKERS_MAX 3
/* A worker's wake-latency histogram: 2 us a bucket, the last also holding
 * everything later. */
#define LE_FX_WAKE_BUCKETS 16
#define LE_FX_WAKE_BUCKET_NS 2000

typedef struct le_fx_worker_snapshot {
  /* Rounds this worker woke for, and how long after the callback's wake it
   * was running (mean, worst, histogram). */
  uint64_t wakes;
  uint32_t wake_mean_ns;
  uint32_t wake_max_ns;
  uint64_t wake_buckets[LE_FX_WAKE_BUCKETS];
  /* Jobs it ran, and how long each took (mean, worst, sum). */
  uint64_t jobs;
  uint32_t job_mean_ns;
  uint32_t job_max_ns;
  uint64_t job_total_ns;
} le_fx_worker_snapshot;

typedef struct le_fx_workers_telemetry {
  int32_t requested; /* le_engine_set_fx_workers's count */
  /* The workers running: 0 until the engine is configured or started, and
   * fewer than requested when the kernel refused one its core or its
   * real-time priority. What the effects admission counts. */
  int32_t running;
  /* Since the workers started: the rounds released to them, the jobs the
   * callback ran itself in those rounds, and the rounds whose join waited
   * for a job a worker had started (how long: mean, worst). */
  uint64_t rounds;
  uint64_t callback_jobs;
  uint64_t join_waits;
  uint32_t join_wait_mean_ns;
  uint32_t join_wait_max_ns;
  le_fx_worker_snapshot worker[LE_FX_WORKERS_MAX];
} le_fx_workers_telemetry;

/* Lock-free snapshot of engine state, published by the audio thread and read by
 * Dart on a render-rate timer. Fields are individually atomic; readers may see
 * a one-frame-stale mix across fields, which is fine for metering/UI. */
typedef struct le_snapshot {
  int32_t running;            /* 0/1: device is open and the callback is live */
  /* 0/1: the pinned (or default) device is currently present. DISTINCT from
   * `running`: a device can be lost (device_present == 0) while the engine
   * object still "runs" until it is restarted. Set from the RT-adjacent device
   * notification callback; the Dart layer derives a higher-level isConnected
   * from it and drives any reconnection (no reconnection happens in native). */
  int32_t device_present;
  int32_t sample_rate;
  int32_t buffer_frames;
  int32_t input_channels;     /* negotiated hardware capture channels */
  int32_t output_channels;    /* negotiated hardware playback channels */
  /* Bitmask of input channels excluded from recording/monitoring/routing
   * because their hardware (Core Audio) label matches "loopback". Such channels
   * are skipped in the capture average and in monitoring, and are stripped from
   * any track input mask. Always 0 off macOS / when no label matches. */
  uint32_t excluded_input_mask;
  uint64_t frames_processed;  /* total frames seen by the callback */
  /* Device dropouts (xruns) since the device started, as reported by the
   * backend, every class summed. The direct ALSA path tallies miniaudio's
   * -EPIPE recoveries and its slipped-playback resyncs (#722), so this finally
   * moves on Linux. Still 0 on CoreAudio, which exposes no xrun signal at all —
   * read le_callback_telemetry's gap detector there. The per-class breakdown is
   * le_cb_window_snapshot.xruns; see its note for how the two relate.
   * Monotonic; cleared on each fresh start. */
  uint32_t xrun_count;
  float input_rms;            /* 0..1 */
  float input_peak;           /* 0..1 */
  float output_rms;           /* 0..1 */
  int32_t latency_state;      /* le_latency_state */
  /* The request the latency state belongs to (le_engine_measure_latency_path):
   * published together with the state, so a caller waits for its own request
   * and never reads a previous measurement's DONE. 0 before any request. */
  uint32_t latency_request;
  double measured_latency_ms; /* valid when latency_state == LE_LATENCY_DONE */

  /* Looper transport (free mode: the first finalized recording sets the one
   * master loop length; everything else plays/overdubs against it). */
  int32_t master_length_frames;   /* 0 until the first recording is finalized */
  int32_t master_position_frames; /* current loop playhead */

  /* Record-offset latency compensation (frames). Recorded/overdubbed input is
   * written this many frames earlier in the loop so it aligns with what the
   * player heard. Auto-set by a latency measurement; manually overridable. */
  int32_t record_offset_frames;

  /* Added latency (frames) of the highest-latency audible or monitored lane
   * chain: each chain's enabled effects summed (they run in series), the
   * largest chain taken. The octaver adds LE_PV_LATENCY frames at
   * 48 kHz (engine_fx.h; both PV and PSOLA modes); at any other rate its
   * kernel runs at 48 kHz between two resamplers, whose filters add to it
   * (1188 frames at 44.1 kHz, 2568 at 96 kHz). The Distortion adds 2 to 4
   * frames, depending on the rate (#1547).
   * The Degrade adds 7 at 96 kHz, where it runs at 48 kHz between
   * half-bands.
   * The Whammy, the Dual Octaver and the Studio Pitch Shift add 404 frames
   * at 48 kHz (371 at 44.1 kHz, 806 at 96 kHz), their delay at unison, the
   * least they delay; Smart Tune adds 898 at 48 kHz (826 at 44.1 kHz, 1787
   * at 96 kHz). The Vocal Pitch Shift adds 1536 at 48 kHz (1411 at 44.1 kHz,
   * 3072 at 96 kHz), its delay at unison. The Harmonizer adds 815 at 48 kHz
   * (748 at 44.1 kHz, 1631 at 96 kHz), counted also with a Voice Delay of
   * 18 ms or more, when its lead is on time. Every other effect adds 0.
   * The Dart layer
   * divides by sample_rate to show milliseconds and warn a performer
   * monitoring through such a chain. PURELY informational: this
   * does NOT feed record_offset_frames or any compensation — it only surfaces
   * the lag so the UI can suggest the lower-latency choice. */
  int32_t fx_added_latency_frames;

  /* Global master output gain (0..1) applied post-mix to the final output, after
   * every track/lane/monitor lane has summed in. 1.0 (unity) by default and on
   * every fresh configure. Set via le_engine_set_master_gain. */
  float master_gain;

  /* Structural output gate, one bit per hardware output channel (bit c => output
   * c is ENABLED). A disabled output is removed as a mix target — skipped in the
   * fan-out regardless of any lane/monitor mask pointing at it — while its stored
   * route masks are preserved (turning it back on restores them). Default: all
   * enabled (every bit in [0, output_channels) set) on a fresh configure, so the
   * absence of any gate is "all outputs on". Outputs beyond the device channel
   * count are reported enabled but never sounded. Set via
   * le_engine_set_output_enabled. */
  uint32_t output_enabled_mask;

  /* Performance-recording capture (le_perf_arm / le_perf_disarm). No separate
   * status ABI — these three atomics are the whole surface for this slice
   * (part 2 adds file-drain progress alongside them). */
  int32_t perf_armed;      /* 0/1: the RT taps are live */
  uint64_t perf_frames;    /* frames processed since the most recent arm */
  uint32_t perf_overruns;  /* dropped capture frames (ring full) since arm */
  /* Frames of digital silence the drain thread SUBSTITUTED into the capture
   * files since arm, because the audio they should have held never reached
   * it, summed over every file it writes (master + each monitored input).
   * A superset of perf_overruns' consequences: every dropped frame is
   * zero-filled, but a zero-fill can also come from audio that was counted
   * (perf_frames) yet never tapped. Read it as zero vs non-zero: non-zero
   * means the take contains silence the performer did not play -- #710's
   * audible flickers -- so the app latches it into the capture's glitch
   * flag exactly like perf_overruns. The per-gap positions stay in the
   * sidecar's `overrun_gaps`; this is the never-saturating total. */
  uint64_t perf_zero_filled_frames;
  /* 0/1: the drain thread stopped ITSELF because a write failed -- disk full,
   * a quota, a read-only remount, an I/O error. Published here because the
   * stop was otherwise invisible to the app: the thread stopped, the capture
   * stayed "armed", its handles stayed open, and finalize never ran, leaving
   * raw .pcm that was not even recoverable (#640, #652). Latches for the life
   * of the capture; cleared by the next arm. */
  int32_t perf_stopped;

  /* ---- Chromatic tuner (le_engine_set_tuner_input) ----
   *
   * Placed with the other metering floats rather than at the struct tail
   * because the trailing block below documents itself as offset-stable for
   * readers built against the older layout, and these are new fields on a
   * struct that is rebuilt from the header on every generation — the Dart
   * binding is generated, so there is no hand-written reader to keep. */
  float tuner_hz;         /* detected fundamental; 0 = no pitch this frame */
  float tuner_confidence; /* 0..1, YIN's voicing score for that frame */
  /* Echo of the armed channel, -1 when disarmed. Earns its place: without it
   * the UI cannot tell "armed and silent" from "not armed yet", and those two
   * need different words on screen. */
  int32_t tuner_input;
  /* Inputs whose live monitors the tuner is silencing (bit c = input c); 0
   * whenever the tuner is disarmed. Persistent monitor mute is separate and
   * unaffected (le_engine_set_monitor_input_mute). */
  uint32_t tuner_mute_mask;

  /* Tracks. */
  int32_t track_count; /* number of usable tracks (<= LE_MAX_TRACKS) */
  le_track_snapshot tracks[LE_MAX_TRACKS];

  /* ---- tempo grid (trailing on purpose: every pre-existing field keeps its
   * offset, so a reader built against the old layout still reads correctly).
   * All default to grid-off values; with no tempo ever set and quantize off,
   * the engine's behavior is identical to the tempo-free build. */
  float tempo_bpm;      /* denominator-note beats per minute; 0 = unset */
  int32_t ts_num;       /* time-signature numerator (default 4) */
  int32_t ts_den;       /* time-signature denominator, 4 or 8 (default 4) */
  int32_t sync_tempo;   /* 0/1: loop<->grid sync on finalize (default 1) */
  int32_t quantize_div; /* le_grid_div granularity (default 0 = off) */
  int32_t tempo_source; /* le_tempo_source (default 0 = none) */
  /* Whole bars in the master loop, or 0 when no grid relationship exists
   * (sync off, no loop, or the loop predates any grid) or the grid's beats
   * do not make whole bars (loop_beats, #1168). The loop's AUDIO length is
   * never altered by the grid — bars is a derived count. */
  int32_t loop_bars;
  int32_t current_beat; /* 0..ts_num-1 within the bar: loop-driven, or driven
                         * by the count-in / free-running click; 0 idle */

  /* ---- click + count-in (A2; trailing for the same offset-stability reason
   * as the tempo block above). All default to click-off values: mode off,
   * mask 0 (unrouted), volume 1, count-in 0 bars — the untouched engine is
   * bit-identical to the click-free build. */
  int32_t click_mode;   /* le_click_mode (default 0 = off) */
  /* Exact command receipt: acquire commands_settled BEFORE a synchronous
   * snapshot read; do not admit another mode write until the read completes.
   * Revision advances on callback acceptance/refusal, including same-value
   * requests. It resets on configure; the actual mode survives configure. */
  uint32_t click_mode_revision;
  int32_t click_mode_result; /* LE_OK or LE_ERR_INVALID; prior mode on refusal */
  uint32_t click_mask;  /* click output bitmask (default 0 = no outputs) */
  float click_volume;   /* 0..LE_MAX_GAIN (default 1); the click's only gain */
  int32_t count_in_bars; /* count-in length in measures; 0 = off (default) */
  uint32_t record_start_revision;
  int32_t record_start_result; /* prior pair remains on callback refusal */
  int32_t counting_in;   /* 0/1: a count-in is currently running */
  /* Beat countdown while counting in: the number of count-in beats still to
   * come, INCLUSIVE of the one currently sounding (a one-bar 4/4 count-in
   * reads 4, 3, 2, 1, then 0 as the recording starts). 0 when idle. */
  int32_t count_in_beats_left;

  /* ---- looper mode (B2a, D4; trailing for the same offset-stability reason
   * as the tempo/click blocks above). Default MULTI (0) — an untouched
   * engine's mode reads MULTI, today's behavior. See le_looper_mode's doc for
   * the content-lock gate and what each value means. */
  int32_t looper_mode; /* le_looper_mode (default 0 = MULTI) */

  /* ---- primary track (B3, D18 as revised by the accepted design; trailing
   * for the same offset-stability reason as the blocks above). -1 = none
   * (default, and again whenever every track is empty). The engine crowns
   * the FIRST COMPLETED TAKE while nothing is crowned; an explicit re-crown
   * (le_engine_crown_primary) is the timing handoff. The designation
   * survives the primary alone being cleared/undone-to-empty while a sibling
   * still holds audio (so its re-record re-establishes it), and dies with
   * the last take. Every mode publishes it; it only GATES timing in
   * Sync/Band (see le_sync_quantize_active). */
  int32_t primary_track;

  /* ---- MIDI clock send (#1228 Part 6). Clock messages that went to an
   * output over 1 ms after their time, or were lost on the way to it, since
   * the engine was created. See le_engine_set_clock_output. */
  uint32_t clock_send_late_ticks;

  /* ---- input clip detector (input clip, S2; trailing for the same
   * offset-stability reason as the blocks above). Defaults to 0 — an
   * untouched engine reports no HOT input. */
  /* Bit c: HOT — a rail-run (LE_CLIP_RUN consecutive raw samples at
   * |s| >= LE_CLIP_LEVEL) was seen on input c within the last
   * LE_CLIP_HOLD_MS of processed audio. Detected on the RAW device buffer,
   * so the flag reflects the ADC. Loopback-excluded inputs never flag. */
  uint32_t input_clip_mask;
  /* Trailing (accepted design, slice 1): the master bus's absolute meter
   * peak, 0..1 (1.0 = full scale), read AFTER the master gain and limiter —
   * what actually reaches the outputs. Sums can clip when no single track
   * does, so the stage footer meters this rather than the per-track peaks.
   * Sibling of output_rms above.
   * Every meter peak here (input_peak, output_peak, input_peaks,
   * monitor_peaks, output_peaks and a track's peak, peak_l and peak_r) is
   * a peak meter (SEG-114): it takes a block's peak at once and otherwise
   * falls 11.8 dB/s (LE_METER_FALL_DB_PER_S, 20 dB in 1.7 s), reading 0
   * under -120 dBFS. Lane peaks, instrument_peaks and the instrument
   * sources' input_peaks are still the last block's. */
  float output_peak;
  /* ---- record start settings (accepted design, slice 2b; trailing).
   * Quantize is the control-side gate; auto_record and count_in_bars are
   * decoded together from the callback's applied recording-start choice.
   * le_engine_set_record_start publishes the exclusive pair together. */
  int32_t quantize;    /* 0/1: the global loop-grid record quantize gate */
  int32_t auto_record; /* 0/1: sound-activated record start */
  float overdub_feedback; /* the global coefficient, 0..1 (default 1) */
  /* ---- per-channel meters and capture trim (accepted design, slice 3;
   * trailing). Absolute meter peaks (see output_peak) may exceed unity;
   * they are not clamped.
   * input_peaks[c] is input c's RAW device level (before the trim, like
   * input_clip_mask, so a hot ADC reads hot however the trim is
   * set); monitor_peaks[c] is its post-chain/gain/pan stereo peak BEFORE
   * output folding (0 while off, muted or without an enabled route).
   * output_peaks[c] follows master gain/limiter but EXCLUDES click.
   * input_trim[c] is the capture gain le_engine_set_input_trim holds
   * (linear, default 1). Indexed by source; device entries past the
   * device's channel count read 0 (trim 1). Instrument sources (#1197,
   * LE_INSTRUMENT_SOURCE_BASE + k) report their bus's block peak as the
   * input peak and a trim of 1. */
  float input_peaks[LE_MAX_SOURCES];
  float monitor_peaks[LE_MAX_SOURCES];
  float output_peaks[LE_MAX_CHANNELS];
  float input_trim[LE_MAX_SOURCES];
  uint32_t mix_revision; /* last wholly applied mix transaction */
  /* ---- output buses (slice 3b; trailing). output_bus_count is how many
   * the device has ((output_channels + 1) / 2); entries past it read the
   * defaults. */
  int32_t output_bus_count;
  float output_level[LE_MAX_OUTPUT_BUSES];   /* 0..1, default 1 */
  int32_t output_muted[LE_MAX_OUTPUT_BUSES]; /* 0/1 */
  int32_t output_mono[LE_MAX_OUTPUT_BUSES];  /* 0/1 */
  float output_balance[LE_MAX_OUTPUT_BUSES]; /* -1..1 */
  /* Advances on every Cut all sound the audio thread applied. */
  uint32_t tail_reset_rev;
  /* The capture policy of the armed take (1 = Follow output volume), or the
   * policy the next arm would freeze while not armed. */
  int32_t perf_follow_output;
  /* The output bus the armed take captures (the first bus with an enabled
   * channel at arm), or the one the next arm would capture; -1 when no
   * output is enabled. The offline render replays this bus's level and
   * mute under Follow output volume. */
  int32_t perf_capture_bus;
  float perf_output_level;
  int32_t perf_output_muted;
  uint32_t perf_capture_mask;
  uint32_t perf_output_enabled_mask;
  /* NOTE: the audio-callback telemetry (#722) is deliberately NOT here — see
   * le_callback_telemetry and le_engine_get_callback_telemetry. */
  /* One coherent applied timing tuple, never producer desired state. */
  uint32_t record_timing_revision;
  int32_t record_timing_result;
  int32_t record_timing_overrides[LE_MAX_TRACKS];
  /* ---- Instruments (#1197; trailing) ----
   * instrument_patch[k]: the patch slot k plays (-1: none), as applied by the
   * callback. instrument_voices[k]: its sounding voices (held or releasing,
   * not fading). instrument_peaks[k]: the block peak of its bus.
   * voices_stolen / voices_stolen_hard: voices taken for new notes with a fade / without
   * one (no room). synth_epoch: bumped whenever the synth is re-initialised
   * (configure, reopen); every voice and latch is gone after a change.
   * instrument_events_refused: note-ons refused because the event ring was
   * full. instrument_fallback_blocks: blocks larger than the bus scratch,
   * which render no instrument audio. */
  int32_t instrument_patch[LE_MAX_INSTRUMENTS];
  int32_t instrument_voices[LE_MAX_INSTRUMENTS];
  float instrument_peaks[LE_MAX_INSTRUMENTS];
  uint32_t voices_stolen;
  uint32_t voices_stolen_hard;
  uint32_t synth_epoch;
  uint32_t instrument_events_refused;
  uint32_t instrument_fallback_blocks;
  /* sustain contributors refused because an instrument already had
   * LE_SYNTH_SUSTAIN_MAX (16) (#1197 Part 2c) */
  uint32_t instrument_sustain_refused;
  /* instrument_device[k]: the device slot k plays (LE_INST_DEVICE_*; 0:
   * none, then instrument_patch[k] says what it plays), as applied by the
   * callback (SEG-109). */
  int32_t instrument_device[LE_MAX_INSTRUMENTS];
  /* ---- native MIDI input (#1228 Part 1; trailing). Totals across all
   * LE_MAX_MIDI_PORTS ports since the engine was created: events delivered
   * from the current binding, events dropped as stale (pushed by a binding
   * that has since ended), gaps (places where a full ring or an OS overrun
   * lost messages), ports that went lost, and binding changes (an attach,
   * detach, rebind or close, counted once per drain that sees the
   * generation move). midi_in_attached_mask has bit p set while a capture is
   * attached to p. */
  uint32_t midi_in_events;
  uint32_t midi_in_stale;
  uint32_t midi_in_overflows;
  uint32_t midi_in_lost;
  uint32_t midi_in_attached_mask;
  uint32_t midi_in_rebinds;
  /* Trailing (#1179): the global Speed the callback applies, as
   * numer/denom (1/2, 1/1, 2/1, 4/1 or 8/1; 1/1 before any request). */
  int32_t speed_numer;
  int32_t speed_denom;
  /* Trailing (#1179 Part 3a): 1 while Transpose is bypassed globally. */
  int32_t transpose_bypass;
  /* Seconds each capture ring of the most recent take was granted
   * (le_perf_target.ring_seconds after the memory cap); 0 before any arm. */
  int32_t perf_ring_seconds;
  /* ---- performance take accounting (#1198; trailing) ---- */
  /* Why the most recent take stopped: an le_perf_stop_reason, NONE while it
   * runs. Survives disarm; reset by the next arm. */
  int32_t perf_stop_reason;
  /* Bytes the drain has written for the take: part headers and samples,
   * events.log and layer files. */
  uint64_t perf_bytes_written;
  /* The first capture frame a ring could not take, or UINT64_MAX. A take
   * that drops a frame ends there (LE_PERF_STOP_SLOW_STORAGE). Neither this
   * nor perf_overruns moves once the take has stopped: a full ring after a
   * stop is not part of the take. */
  uint64_t perf_first_drop_frame;
  /* Samples above full scale (|x| > 1.0) across every stream so far. */
  uint64_t perf_overs;
  /* The streams the armed take captures (or the next arm would: the first
   * enabled output pair, every monitored input as heard, and every input
   * the device has and every instrument with a patch raw), and the
   * bytes one frame of all of them takes, so the app can tell whether a
   * volume holds a minimum take of every stream before it arms. 0 when
   * nothing could be captured. */
  int32_t perf_capture_streams;
  uint32_t perf_capture_frame_bytes;
  /* Checkpoints of the most recent take that could not be written (a failed
   * sync or slot write); each leaves the other slot standing and the take
   * running. Reset by the next arm. */
  uint32_t perf_checkpoint_failures;
  /* Trailing (#1168): whole beats (denominator notes) in the master loop, the
   * grid's own count, or 0 with no grid. loop_bars * ts_num when the loop is
   * whole bars; a Divide of a sole 1- or 3-bar loop keeps the tempo and
   * leaves 2 or 6 beats with loop_bars 0. */
  int32_t loop_beats;
  /* ---- MIDI clock sync (#1228 Part 2; trailing). clock_state is an
   * le_clock_state; clock_source_port is -1 for Internal. clock_bpm is the
   * external tempo for display (0.1 BPM steps with hysteresis, Segno's
   * denominator-note unit; the last value is kept while LOST, 0 before the
   * first acquisition). clock_out_of_range is 1 while a steady clock lies
   * outside 30..300 BPM in the current signature. clock_pulses counts every
   * pulse received or recognised as missed since the source was selected
   * (low 32 bits). clock_receipt is the sequence of the last applied
   * le_engine_set_clock_sync, clock_result its outcome (LE_OK or
   * LE_ERR_SYNC_LOCKED). clock_losses counts Synced -> Lost transitions. */
  int32_t clock_state;
  int32_t clock_source_port;
  int32_t clock_follow_transport;
  int32_t clock_loss_policy;
  float clock_bpm;
  int32_t clock_out_of_range;
  uint32_t clock_pulses;
  uint32_t clock_receipt;
  int32_t clock_result;
  uint32_t clock_losses;
  /* Trailing (#1179 Part 4a): the tempo the takes were recorded at (0 with
   * no master), the Follow tempo default every track inherits (0 = keep the
   * recorded speed), and what a song-tempo change does now
   * (le_tempo_follow_state). */
  float recorded_tempo_bpm;
  int32_t follow_tempo;
  int32_t tempo_follow;
  /* Trailing (#1179 Part 4a-ii): the Pitch default every track inherits
   * (0 Unchanged, the default; 1 Follows speed). */
  int32_t pitch_follows_speed;
  /* Trailing (#1179 Part 4b): the master length recorded_tempo_bpm
   * measured (0 with none). A Session saves the pair, so a recall commits
   * the takes at the tempo they were laid down at and retimes from there. */
  int32_t recorded_length_frames;
  /* Trailing (#1077): the Song or Band section waiting for the sounding
   * section's end (-1: none) and the fraction of that wait already played,
   * 0..1 (0 with none, and while the sounding section is still recording
   * its first take; it stays below 1 until the handoff clears it). */
  int32_t song_queued_track;
  float song_queue_progress;
  /* Trailing (#1077): the Song or Band section (#1323; never a rhythm track)
   * that sounded most recently, -1 for none. It survives a Stop; it is
   * forgotten when that track empties, on a mode switch and on configure,
   * and is never saved with a session. */
  int32_t song_last_section;
  /* Trailing (#1323): 1 when the waiting request is a Record (a new take,
   * or an overdub: from the section's top in Song, in phase with the
   * shared loop in Band), 0 for a Play or with none. It,
   * the track and the progress are decoded from ONE atomic word, so they
   * always describe the same request. */
  int32_t song_queue_record;
  /* Trailing (#1733): the chain slots still running a tail after their
   * switch went off (bit s: slot s, le_fx_type_drains), by chain: each
   * monitored input's, each lane's, each track's, the All tracks chain's
   * (any of its per-output instances) and each output's. A slot is clear
   * once its tail is quiet for its whole delay memory, when it is switched
   * back on, retyped, or leaves the chain. */
  uint64_t fx_draining_monitor[LE_MAX_MONITORED_INPUTS];
  uint64_t fx_draining_lane[LE_MAX_TRACKS][LE_MAX_LANES];
  uint64_t fx_draining_track[LE_MAX_TRACKS];
  uint64_t fx_draining_all_tracks;
  uint64_t fx_draining_output[LE_MAX_OUTPUT_BUSES];
  /* Trailing (#1936): 1 while the beat analysis decides a free first take's
   * bar count; the tempo and bars may still change until it reads 0 (at
   * most a second). */
  int32_t tempo_settling;
  /* Trailing (#1936): while a free first take records, the analysis's live
   * tempo estimate in BPM and its confidence (larger is surer); both 0 with
   * none. The take's bar count is not decided by these. */
  float tempo_estimate_bpm;
  float tempo_estimate_confidence;
  /* Trailing (#1936): the track whose take the estimate is of, -1 with
   * none; another track recording at the same time has no estimate. */
  int32_t tempo_estimate_track;
  /* Trailing (#1197 Part 7b): bit k is set while a sustain contributor
   * holds instrument slot k (a CC64 from its MIDI device, a pedal or
   * control), as the callback last applied it. A kit takes none. */
  uint32_t instrument_sustain_mask;
  /* Trailing (SEG-73): how many times each output has met a NaN or an
   * infinity since the engine was created. The bad samples play as silence
   * and never reach the output's effects; an effect that made one itself
   * starts again from silence at the end of the block. A fault of either kind
   * that goes on counts at most ten times a second. */
  uint32_t output_fault_count[LE_MAX_OUTPUT_BUSES];
  /* Trailing (#1228 Part 3b): 1 while the loops do not run at the external
   * clock's tempo: the change waits for a take, an overdub, an arm or a
   * count-in to end, or this loop cannot be retimed (no beat grid, or no room
   * for the new length). */
  int32_t clock_tempo_held;
  /* Trailing (#1228 Part 3b): how many times a tempo change on the external
   * clock left a track with Follow tempo Off at its recorded speed, off the
   * song's tempo, since the source was selected. */
  uint32_t clock_detaches;
  /* Trailing (#1228 Part 4): the tracks the external clock's Stop stopped,
   * which its Continue plays from where they stopped (bit t: track t). 0 with
   * none; a local Play or Record forgets them. */
  uint32_t clock_resume_mask;
  /* Trailing (#1228 Part 4): how many Song Positions were ignored because
   * the rig was playing, recording, armed, counting in or about to start,
   * since the source was selected. */
  uint32_t clock_spp_refused;
  /* Trailing (SEG-203): Band's rhythm tracks, bit c for track c
   * (le_engine_set_rhythm_tracks). Default 1: track 1. */
  uint32_t rhythm_mask;
  /* Trailing (SEG-293): how many tapped tempos were refused because the loops
   * that follow them would pass max_loop_frames, counted since the engine was
   * created and never reset. The interval is known only to the callback, so
   * le_engine_tap_tempo answered LE_OK; the host reports each increase. */
  uint32_t tap_tempo_refusals;
  /* Trailing (SEG-306): the Quantize note value every track inherits (a
   * le_quantize_note), its amount in percent, and 1 while every track plays
   * as played. */
  int32_t loop_quantize;
  int32_t loop_quantize_amount;
  int32_t loop_quantize_bypass;
  /* Trailing (SEG-327): 1 from le_perf_disarm until every file of the take is
   * written. Nothing reads the take before that, and no other is armed. */
  int32_t perf_saving;
} le_snapshot;

/* What a song-tempo change does now (le_snapshot.tempo_follow, #1179 Part
 * 4a). With no content, or only loops recorded before any tempo was set
 * (SEG-278), the tempo is free. With content that used the tempo it retimes
 * the shared clock only on a beat grid (Multi, Sync or Band with a tempo)
 * with at least one track following, and never while a track records,
 * overdubs, is armed or launching, or a count-in runs. */
typedef enum le_tempo_follow_state {
  LE_TEMPO_FOLLOW_FREE = 0,        /* nothing recorded holds the tempo */
  LE_TEMPO_FOLLOW_RETIMES = 1,     /* a change retimes the recorded tracks */
  LE_TEMPO_FOLLOW_NO_GRID = 2,     /* locked: no beat grid to follow */
  LE_TEMPO_FOLLOW_NO_FOLLOWER = 3, /* locked: no track follows the tempo */
  LE_TEMPO_FOLLOW_BUSY = 4,        /* locked while capture, arm or count-in */
} le_tempo_follow_state;

/* ============================ Plugin hosting ==============================
 * Discovery of installed VST3 / CLAP audio-effect plugins. This first slice is
 * SCAN ONLY: no plugin is loaded into the audio graph, no audio thread is
 * touched. The whole surface runs on the control thread and an engine-owned
 * dedicated scan thread (see le_plugin_scan_begin) — never the audio callback.
 *
 * The hosting backends are compiled only in a SEGNO_ENABLE_PLUGINS build (macOS
 * today); other builds link a stub that reports "no plugins" so the symbols
 * always resolve over FFI. */

/* The plugin format a descriptor was discovered in. */
typedef enum le_plugin_format {
  LE_PLUGIN_VST3 = 0,
  LE_PLUGIN_CLAP = 1,
} le_plugin_format;

/* One discovered plugin class. Fixed-size POD so it round-trips over FFI like
 * le_device_info. A *failed* candidate (a file that could not be loaded or
 * described) is reported as an entry with an EMPTY `id` and `name`/`path` set to
 * the offending file, so a single broken plugin surfaces in the list instead of
 * aborting the scan (umbrella D-SCAN). The Dart layer treats `id == ""` as the
 * unavailable/failed marker. */
typedef struct le_plugin_desc {
  char id[256];    /* VST3 TUID as 32 hex chars / CLAP descriptor id — stable
                    * identity. Empty for a failed-to-scan entry. */
  char name[128];
  char vendor[128];
  char path[1024]; /* the .vst3 bundle / .clap file the class lives in */
  int32_t format;  /* le_plugin_format */
  uint32_t version; /* packed major<<16 | minor<<8 | patch, parsed from the
                     * plugin's version string (0 if unknown) */
} le_plugin_desc;

/* Opaque engine handle. */


LE_EXPORT int32_t le_engine_set_mix(le_engine* engine,
                                    const le_mix_settings* settings);
LE_EXPORT int32_t le_engine_record_with_image(le_engine* engine, int32_t channel,
                                              const le_record_image* image);

/* ---- The heard image (#1713) ----
 *
 * A take recorded through effects keeps two recordings: its clean input (the
 * lane's take, which every edit, export and session reads as before) and its
 * heard image, the stereo output of the input chain's Pre run it recorded
 * through (#1741; le_fx_recipe.pre_count), captured sample-aligned with it
 * (le_record_image.heard_mask). The image follows the take through
 * overdubs, Undo, Redo, Peel and Clear's restore: each undo layer has its
 * own. A lane plays its image instead of running its chain's Pre run
 * whenever its source is HEARD (the default) and its live slot holds one,
 * and its Post entries run live over the image, ringing out past a Stop; a
 * lane without an image plays its clean take through its chain, exactly as
 * before. Switching crossfades over about 10 ms. */
#define LE_LANE_SOURCE_HEARD 0
#define LE_LANE_SOURCE_CLEAN 1

/* What lane [lane] of [channel] plays: LE_LANE_SOURCE_HEARD, its image where
 * it has one, or LE_LANE_SOURCE_CLEAN, its clean take through its chain (an
 * edited take, re-amped). A direct store; works while stopped. */
LE_EXPORT int32_t le_engine_set_lane_source(le_engine* engine, int32_t channel,
                                            int32_t lane, int32_t source);

/* Gives lane [lane]'s live take an image that is its clean signal in both
 * planes (what a take with no effects was heard as), so an overdub through
 * the input's effects can be captured into it. LE_OK when the live slot
 * already holds one. LE_ERR_NOT_READY while the track captures, drains a
 * punch-out, edits its length or bounces, or while an earlier attach is in
 * flight; LE_ERR_INVALID for a track or lane with no take, or on allocation
 * failure. The image is installed by the next callback, ahead of anything
 * posted after this, so a punch-in posted next captures into it. */
LE_EXPORT int32_t le_engine_heard_attach(le_engine* engine, int32_t channel,
                                         int32_t lane);

/* Returns the miniaudio + engine version string (never NULL). */
LE_EXPORT const char* le_version(void);

/* Detects a cable-free loopback capture path (PulseAudio monitor / virtual
 * driver / backend built-in loopback) by enumerating capture devices. Fills
 * *out and returns LE_OK, or LE_ERR_INVALID for a null argument / enumeration
 * failure. */
LE_EXPORT int32_t le_detect_loopback(le_loopback_info* out);

/* Enumerates the host's playback (output) devices into `out`, a caller-allocated
 * array with room for `max` entries, and writes the number filled into *count
 * (clamped to `max`). Returns LE_OK, or LE_ERR_INVALID for a null argument,
 * non-positive `max`, or an enumeration failure. Uses a transient ma_context, so
 * it is safe to call while an engine is already started. */
LE_EXPORT int32_t le_enumerate_playback_devices(le_device_info* out, int32_t max,
                                                int32_t* count);

/* Like le_enumerate_playback_devices but for capture (input) devices. */
LE_EXPORT int32_t le_enumerate_capture_devices(le_device_info* out, int32_t max,
                                               int32_t* count);

/* ---- The interface's input switches (#1646, engine_interface.c) ----
 *
 * What the interface Segno records from lets software set on each input:
 * the level (Line or Inst, which some drivers call Hi-Z), Pad, Air and 48 V
 * phantom power. The engine reads them from the interface and writes a change
 * straight to it; the interface keeps its own settings, so nothing is stored
 * or re-applied. Which switches a card has comes from an adapter chosen by
 * what the card is (its USB vendor and its control names): one per driver
 * family, and a generic one. Linux only; elsewhere every card reports
 * LE_INTERFACE_NO_CONTROLS. These calls reach the USB device, so call them
 * off the UI thread; never from the audio thread. */

#define LE_INTERFACE_MAX_INPUTS 16
#define LE_INTERFACE_MAX_PHANTOM 8

typedef enum le_interface_state {
  LE_INTERFACE_NO_CONTROLS = 0, /* nothing to set from here: use the
                                 * interface's own switches */
  LE_INTERFACE_CONTROLS = 1,
  LE_INTERFACE_SETUP_MODE = 2,  /* a Focusrite unit in its setup (MSD) mode,
                                 * which hides its controls and its routing */
  LE_INTERFACE_SETUP_MODE_RESTART = 3, /* setup mode turned off; the unit
                                        * needs a power cycle */
} le_interface_state;

/* What le_interface_input_set changes. */
typedef enum le_interface_control {
  LE_INTERFACE_LEVEL = 0,   /* index = input; 0 Line, 1 Inst */
  LE_INTERFACE_PAD = 1,     /* index = input; 0 off, 1 on */
  LE_INTERFACE_AIR = 2,     /* index = input; 0 off, 1 on (or Presence),
                             * 2 Presence + Drive */
  LE_INTERFACE_PHANTOM = 3, /* index = phantom group; 0 off, 1 on */
  LE_INTERFACE_SETUP_MODE_OFF = 4, /* index and value unused */
} le_interface_control;

/* One input's switches; -1 where the interface has none. */
typedef struct le_interface_input {
  int32_t level;         /* 0 Line, 1 Inst */
  int32_t pad;           /* 0 off, 1 on */
  int32_t air;           /* 0 off, 1 on or Presence, 2 Presence + Drive */
  int32_t air_choices;   /* 0 none, 2 a switch, 3 Off/Presence/Presence + Drive */
  int32_t phantom_group; /* index into le_interface_inputs.phantom, or -1 */
} le_interface_input;

/* One 48 V switch and the inputs it powers. */
typedef struct le_interface_phantom {
  int32_t first; /* 1-based, as the interface labels its inputs */
  int32_t last;
  int32_t on;    /* 0/1 */
} le_interface_phantom;

typedef struct le_interface_inputs {
  int32_t state;       /* le_interface_state */
  int32_t input_count; /* inputs[0..input_count) are described; input k is
                        * Segno's input k (capture channel k) */
  le_interface_input inputs[LE_INTERFACE_MAX_INPUTS];
  int32_t phantom_count;
  le_interface_phantom phantom[LE_INTERFACE_MAX_PHANTOM];
  char adapter[16]; /* the adapter that claimed the card ("scarlett2",
                     * "scarlett", "generic"), or "" */
} le_interface_inputs;

/* Reads the switches of the card behind capture-device id `uid` (NULL: the
 * system default, which reports LE_INTERFACE_NO_CONTROLS) into *out. Returns
 * LE_OK, or LE_ERR_INVALID for a NULL `out`. */
LE_EXPORT int32_t le_interface_inputs_read(const char* uid,
                                           le_interface_inputs* out);

/* Sets one switch (le_interface_control) of input or phantom group `index`
 * (0-based) on the card behind `uid`, writing only when it differs, and reads
 * it back. Returns LE_OK; LE_ERR_INVALID when the card has no such switch or
 * `value` is out of range; LE_ERR_DEVICE when the card cannot be opened,
 * refuses the write or does not keep the value (a Gen 4 unit refuses while
 * its Autogain runs);
 * LE_ERR_UNSUPPORTED off Linux. */
LE_EXPORT int32_t le_interface_input_set(const char* uid, int32_t control,
                                         int32_t index, int32_t value);

/* ---- Plugin scanning (control thread; runs on a dedicated scan thread) ----
 *
 * le_plugin_scan_begin spawns ONE dedicated OS scan thread (the engine has no
 * thread pool) that walks the standard VST3 / CLAP install locations and loads
 * each candidate under a per-candidate guard, so one broken plugin yields a
 * "failed" entry rather than aborting the scan (D-SCAN). Dart polls
 * le_plugin_scan_poll on a timer and reads finished entries with
 * le_plugin_scan_get. The scan thread never touches the audio callback, so a
 * scan is safe while the engine is running.
 *
 * Only one scan runs at a time. `rescan != 0` is a hint to ignore any native
 * caching (none in this slice — caching lives in the Dart catalog). */

/* Starts an async scan. Returns LE_OK once the scan thread is launched, or
 * LE_ERR_INVALID for a null engine, LE_ERR_ALREADY_RUNNING if a scan is already
 * in progress. */
LE_EXPORT int32_t le_plugin_scan_begin(le_engine* engine, int32_t rescan);

/* Polls scan progress. Any out-pointer may be NULL. *done is 0 while scanning,
 * 1 once the scan thread has finished (or was cancelled). *found is the number
 * of entries currently retrievable via le_plugin_scan_get (grows as the scan
 * proceeds and includes failed entries). *scanned / *total are candidate files
 * processed / discovered. Returns LE_OK, or LE_ERR_INVALID for a null engine. */
LE_EXPORT int32_t le_plugin_scan_poll(le_engine* engine, int32_t* done,
                                      int32_t* found, int32_t* scanned,
                                      int32_t* total);

/* Copies the descriptor at `index` (0-based, < the last polled *found) into
 * *out. Returns LE_OK, or LE_ERR_INVALID for a null argument / out-of-range
 * index. Safe to call during or after a scan. */
LE_EXPORT int32_t le_plugin_scan_get(le_engine* engine, int32_t index,
                                     le_plugin_desc* out);

/* Requests cancellation and joins the scan thread (blocks briefly until the
 * in-flight candidate finishes). Idempotent; safe when no scan is running.
 * Returns LE_OK, or LE_ERR_INVALID for a null engine. */
LE_EXPORT int32_t le_plugin_scan_cancel(le_engine* engine);

/* ---- Plugin slot lifecycle (control thread; D-LIFE) ----
 *
 * An opaque handle to a plugin loaded into one lane / monitor FX chain slot.
 * Valid from a successful le_engine_set_*_plugin until that slot is cleared or
 * the engine is destroyed. The heavy work — instancing, activation, buffer
 * allocation — runs on the CONTROL thread; the audio thread only ever reads an
 * atomically-published "ready" flag and forwards samples. No plugin is ever
 * created, destroyed, or dylib-loaded on the audio callback. */


/* Loads the plugin identified by `plugin_id` (a scanned le_plugin_desc.id) into
 * FX chain slot `index` of a lane (channel, lane) or a monitor input. The load
 * + activate happen here on the control thread, BYPASSED, then the slot is
 * atomically published so the audio thread begins forwarding to it; until ready
 * the slot renders dry passthrough (no click). On success the chain entry's type
 * becomes LE_FX_PLUGIN and *out_slot receives the handle. The entry is activated
 * in the chain the same way as a built-in, via le_engine_set_lane_fx_count /
 * le_engine_set_monitor_input_fx_count. Returns LE_OK, LE_ERR_INVALID for a bad
 * argument / unknown plugin_id, or LE_ERR_DEVICE on a plugin load/activate
 * failure. (out_slot may be NULL if the caller does not need the handle.) */
LE_EXPORT int32_t le_engine_set_lane_plugin(le_engine* engine, int32_t channel,
                                            int32_t lane, int32_t index,
                                            const char* plugin_id,
                                            le_plugin_slot** out_slot);
LE_EXPORT int32_t le_engine_set_monitor_plugin(le_engine* engine, int32_t input,
                                               int32_t index,
                                               const char* plugin_id,
                                               le_plugin_slot** out_slot);

/* Clears a plugin slot: the audio thread is signalled to stop forwarding to it,
 * and the host is destroyed on the control thread only AFTER a published-
 * quiescent handshake (so there is never a use-after-free or an audio-thread
 * free). The chain entry returns to LE_FX_NONE. Idempotent on an empty slot.
 * Returns LE_OK or LE_ERR_INVALID. */
LE_EXPORT int32_t le_engine_clear_lane_plugin(le_engine* engine, int32_t channel,
                                              int32_t lane, int32_t index);
LE_EXPORT int32_t le_engine_clear_monitor_plugin(le_engine* engine,
                                                 int32_t input, int32_t index);

/* ---- Plugin parameters (control thread; D-PARAM) ----
 *
 * A plugin's parameters are a VARIABLE-LENGTH list sourced live from the plugin
 * — separate from the built-in fixed LE_FX_PARAMS surface, which is left
 * untouched. Values are PLAIN (not normalized): VST3's normalized params are
 * converted via normalizedParamToPlain; CLAP params are already plain. */

/* Bit flags for le_plugin_param_info.flags. */
typedef enum le_plugin_param_flags {
  LE_PARAM_AUTOMATABLE = 1 << 0,
  LE_PARAM_READONLY = 1 << 1,
  LE_PARAM_BYPASS = 1 << 2,
  LE_PARAM_HIDDEN = 1 << 3,
  LE_PARAM_STEPPED = 1 << 4,
} le_plugin_param_flags;

/* One plugin parameter's metadata. Fixed-size POD for FFI, like le_plugin_desc. */
typedef struct le_plugin_param_info {
  uint32_t id;        /* stable param id (VST3 ParamID / CLAP clap_id) */
  char name[128];
  char unit[32];
  double min;
  double max;
  double def;         /* default plain value */
  int32_t step_count; /* 0 = continuous; >0 = discrete steps */
  uint32_t flags;     /* le_plugin_param_flags bitmask */
} le_plugin_param_info;

/* The number of parameters the plugin in `slot` exposes. Returns LE_OK, or
 * LE_ERR_INVALID for a null argument. */
LE_EXPORT int32_t le_plugin_param_count(le_plugin_slot* slot, int32_t* count);

/* Copies the metadata of the parameter at `index` (0-based, < count) into *out.
 * Returns LE_OK, or LE_ERR_INVALID for a null argument / out-of-range index. */
LE_EXPORT int32_t le_plugin_param_info_at(le_plugin_slot* slot, int32_t index,
                                          le_plugin_param_info* out);

/* Reads the current plain value of parameter `id` into *plain. Returns LE_OK,
 * or LE_ERR_INVALID for a null argument. */
LE_EXPORT int32_t le_plugin_param_get(le_plugin_slot* slot, uint32_t id,
                                      double* plain);

/* Sets parameter `id` to the plain `value`. THREAD-SAFE: enqueues onto the
 * slot's lock-free SPSC ring, drained into the SDK's own event mechanism
 * (VST3 IParameterChanges / CLAP clap_input_events) at the top of the next
 * process() — never a direct store from the audio thread (D-PARAM). Returns
 * LE_OK, or LE_ERR_INVALID for a null slot. */
LE_EXPORT int32_t le_plugin_param_set(le_plugin_slot* slot, uint32_t id,
                                      double value);

/* Formats parameter `id`'s plain `value` to the plugin's own display string
 * (e.g. "-6.0 dB", "Lowpass"), copied NUL-terminated into out[out_size]. Lets
 * the UI label discrete params and read out continuous ones in real units.
 * CONTROL THREAD. Returns LE_OK, LE_ERR_INVALID for a null argument, or
 * LE_ERR_UNSUPPORTED when the plugin offers no text for it. */
LE_EXPORT int32_t le_plugin_param_value_text(le_plugin_slot* slot, uint32_t id,
                                             double value, char* out,
                                             int32_t out_size);

/* ---- Native editor window (MAIN THREAD; macOS only) ---- */

/* Opens the plugin's own native editor in a HOST-OWNED top-level OS window
 * (D-WIN) — not embedded in the Flutter tree. Idempotent: a second call while
 * the editor is already open is a no-op success. Returns LE_OK, LE_ERR_INVALID
 * for a null slot, or LE_ERR_UNSUPPORTED when the plugin has no editor / the
 * platform view type is unsupported (or on a non-macOS build). */
LE_EXPORT int32_t le_plugin_editor_open(le_plugin_slot* slot);

/* Force-closes the editor window and detaches the plugin view (D-WIN teardown).
 * Idempotent: closing an already-closed editor is a no-op success. Returns
 * LE_OK, or LE_ERR_INVALID for a null slot. */
LE_EXPORT int32_t le_plugin_editor_close(le_plugin_slot* slot);

/* Writes 1 into *open if the editor window is currently open, else 0. Returns
 * LE_OK, or LE_ERR_INVALID for a null argument. */
LE_EXPORT int32_t le_plugin_editor_is_open(le_plugin_slot* slot, int32_t* open);

/* ---- Opaque plugin state, for session persistence (MAIN THREAD; D-P1) ---- */

/* Writes the byte size of the plugin's current opaque state into *bytes.
 * Returns LE_OK, LE_ERR_INVALID for a null argument, or LE_ERR_UNSUPPORTED when
 * the plugin exposes no state (then *bytes is 0). */
LE_EXPORT int32_t le_plugin_state_size(le_plugin_slot* slot, int32_t* bytes);

/* Captures the plugin's opaque state into `buf` (capacity `cap`), writing the
 * full byte size into *written. If `cap` is smaller than *written (or `buf` is
 * NULL), nothing is copied — the caller should retry with a buffer of at least
 * *written bytes. Returns LE_OK, LE_ERR_INVALID for a null slot/`written`, or
 * LE_ERR_UNSUPPORTED when the plugin has no state. */
LE_EXPORT int32_t le_plugin_state_get(le_plugin_slot* slot, uint8_t* buf,
                                      int32_t cap, int32_t* written);

/* Restores the plugin from an opaque state blob previously captured with
 * le_plugin_state_get. Returns LE_OK, LE_ERR_INVALID for a null slot (or null
 * `buf` with `bytes` > 0), or LE_ERR_UNSUPPORTED when the plugin rejects it. */
LE_EXPORT int32_t le_plugin_state_set(le_plugin_slot* slot, const uint8_t* buf,
                                      int32_t bytes);

/* Allocates an engine. Returns NULL on allocation failure. */
LE_EXPORT le_engine* le_engine_create(void);

/* Stops (if running) and frees the engine. Safe to call with NULL. */
LE_EXPORT void le_engine_destroy(le_engine* engine);

/* Opens the default duplex device with `config` and starts the audio callback.
 * Allocates the track buffers before the device starts. Returns LE_OK or an
 * le_result error. */
LE_EXPORT int32_t le_engine_start(le_engine* engine, const le_config* config);

/* Stops and closes the device. Returns LE_OK or an le_result error. */
LE_EXPORT int32_t le_engine_stop(le_engine* engine);

/* What le_engine_reopen did with the recorded material (#1140). */
typedef enum le_reopen_outcome {
  LE_REOPEN_RETAINED = 0,     /* loops, history, Fade kept; tracks STOPPED */
  LE_REOPEN_CLEARED_RATE = 1, /* the device negotiated another sample rate */
  LE_REOPEN_CLEARED_CAP = 2,  /* max_loop_frames differs from the buffers */
  LE_REOPEN_RETAINED_PARTIAL = 3, /* retained, except the tracks named in the
                                   * dropped mask: a Clear/Undo/Redo/cancel or
                                   * Session commit on them was still
                                   * unapplied at the loss */
} le_reopen_outcome;

/* Reopens the audio device after a loss WITHOUT discarding the recorded loops
 * (#1140). Requires a stopped (le_engine_stop) engine that was started
 * before: LE_ERR_ALREADY_RUNNING while running, LE_ERR_NOT_RUNNING when never
 * configured (a cold engine goes through le_engine_start). Opens the device
 * like le_engine_start, then — at the same negotiated sample rate and loop
 * cap — keeps every lane's PCM, the undo/redo history, loop multiples, take
 * ids and the crown, and brings each content track back STOPPED at the loop
 * head with its Fade frozen (the ramp resumes toward its target at the
 * original full-travel rate on the next Play). A take still capturing at the
 * loss is dropped: a first recording leaves its track EMPTY, an in-progress
 * overdub pass is reverted sample-exactly (committed layers stay), a take
 * still in its seam crossfade or trailing fold goes with it. Recording never
 * resumes. A track whose Clear/Undo/Redo/cancel or Session commit the audio
 * thread never applied is dropped the same way — EMPTY, its history gone —
 * and named in *dropped_track_mask (bit t = track t, NULL to not ask), with
 * *outcome LE_REOPEN_RETAINED_PARTIAL; every other track is retained. A
 * drop that empties the rig resets the master as a clear does. Only another
 * sample rate or loop cap clears the whole engine, exactly as le_engine_start
 * does, with *outcome LE_REOPEN_CLEARED_RATE / _CAP and a zero mask. A
 * running performance capture ends with DEVICE_CHANGED either way. Every
 * setting the host replays after a start (routing, mix, FX, monitors,
 * output gates) is reset here too; routes to inputs or outputs
 * the new device lacks stay silent.
 *
 * With config->keep_material set, a reopen that would clear the whole engine
 * (another sample rate or loop cap) closes the device again and returns
 * LE_ERR_WOULD_CLEAR with *outcome naming why; the material stays untouched
 * and stopped.
 *
 * *opened_rate (may be NULL) receives the sample rate the device opened at,
 * whenever it opened, the refused open included, so a caller can name the
 * rate a refused device would have run.
 *
 * Returns LE_OK or an le_result error. A failed open changes nothing (the
 * material is still held, still stopped, *outcome and the mask untouched), so
 * the caller may retry. A failed start returns LE_ERR_DEVICE with the material
 * already settled per *outcome — still retained and stopped on
 * LE_REOPEN_RETAINED / _PARTIAL. */
LE_EXPORT int32_t le_engine_reopen(le_engine* engine, const le_config* config,
                                   int32_t* outcome,
                                   int32_t* dropped_track_mask,
                                   int32_t* opened_rate);

/* ---- device-free test pump ----
 *
 * The two calls a test harness needs to drive the engine deterministically
 * with NO audio device: configure the tracks/buffers, then pump blocks through
 * the same block processor the real device callback runs. Exactly how the
 * native test suite (src/test/test_engine_core.c) exercises the engine; the
 * Dart sequence fuzzer uses these through the generated bindings. NOT part of
 * the app's runtime surface — the app always goes through le_engine_start. */

/* Allocates/resets the track buffers and marks the engine configured, without
 * opening a device. `max_loop_frames <= 0` selects the default (60 s). */
LE_EXPORT int32_t le_engine_configure(le_engine* engine, int32_t sample_rate,
                                      int32_t input_channels,
                                      int32_t output_channels,
                                      int32_t max_loop_frames);

/* le_engine_reopen without the device: the retention decision, the material
 * settle and the runtime reset, on an engine le_engine_configure (or a
 * previous start) already configured. `max_loop_frames <= 0` selects the
 * default, as in le_engine_configure. Same preconditions, results, *outcome
 * values and dropped-track mask as le_engine_reopen. */
LE_EXPORT int32_t le_engine_reopen_configured(le_engine* engine,
                                              int32_t sample_rate,
                                              int32_t input_channels,
                                              int32_t output_channels,
                                              int32_t max_loop_frames,
                                              int32_t* outcome,
                                              int32_t* dropped_track_mask);

/* Flips the published device-present flag to 0 while the engine keeps
 * running — what the backend's device-lost notification does — so a host
 * driving the device-free pump can rehearse its reconnect path (a stop,
 * then le_engine_reopen_configured) without a device to unplug. */
LE_EXPORT void le_engine_mark_device_lost(le_engine* engine);

/* Processes one block exactly like the device callback: drains the command
 * ring, records/mixes `frames` frames from `input` (interleaved f32, may be
 * NULL for silence) into `output`, advances the transport, publishes
 * metering/undo events. frames == 0 still drains rings and advances the
 * per-block maintenance (the test suites' `drain` idiom). */
LE_EXPORT void le_engine_process(le_engine* engine, float* output,
                                 const float* input, uint32_t frames);

/* Copies the current state snapshot into *out. No-op if either pointer is NULL.
 */
LE_EXPORT void le_engine_get_snapshot(le_engine* engine, le_snapshot* out);

/* Copies the audio-callback telemetry (#722) into *out. No-op if either pointer
 * is NULL; a never-started engine fills zeros.
 *
 * Its own entry point rather than a block on le_snapshot, for two reasons. It
 * is a DIAGNOSTIC PULL — a bench readout, a support screen — not render-rate
 * state, and keeping it off le_snapshot is what guarantees a per-callback
 * counter can never leak into the app's projected state and defeat its rebuild
 * dedupe. And it is SIDE-EFFECT FREE: le_engine_get_snapshot also runs
 * le_engine_drain_events (collecting retired undo layers), which a diagnostic
 * read has no business triggering. Pure relaxed atomic loads; safe from the
 * control thread at any time, running or not. */
LE_EXPORT void le_engine_get_callback_telemetry(le_engine* engine,
                                                le_callback_telemetry* out);

/* Asks for [count] effects workers (0..LE_FX_WORKERS_MAX; 0, the default,
 * runs the monitor chains on the callback) and where to run them: [cores]
 * NULL leaves every thread where the scheduler puts it, otherwise it holds
 * count + 1 core numbers, the callback's first and then one per worker, -1
 * for "not pinned". The workers start when the engine is next configured or
 * started, and run at SCHED_FIFO 79, one below the callback, where the
 * callback runs real-time (the ALSA appliance). A worker the kernel refuses
 * its core or its priority is not started: le_engine_get_fx_workers_
 * telemetry reports how many run. Fixed while the device runs, like the
 * device itself: LE_ERR_ALREADY_RUNNING then, LE_ERR_INVALID for a count or
 * core out of range. */
LE_EXPORT int32_t le_engine_set_fx_workers(le_engine* engine, int32_t count,
                                           const int32_t* cores);

/* Copies the effects workers' telemetry (#1515) into *out. No-op if either
 * pointer is NULL. Relaxed loads only; safe from any thread at any time. */
LE_EXPORT void le_engine_get_fx_workers_telemetry(
    le_engine* engine, le_fx_workers_telemetry* out);

/* Copies track `channel`'s snapshot into *out. Out-of-range channels yield an
 * empty track. No-op if either pointer is NULL. */
LE_EXPORT void le_engine_get_track(le_engine* engine, int32_t channel,
                                   le_track_snapshot* out);

/* Copies up to `max_points` of the loop waveform — peaks of the mixed output
 * indexed by position across exactly one master loop (bucket 0 = loop start),
 * each in 0..1 — into `out`; returns the number written. Pair with the
 * snapshot's master_position/master_length for the playhead. Lock-free read of
 * the audio thread's loop-visualization buffer; empty until a loop exists. */
LE_EXPORT int32_t le_engine_read_visual(le_engine* engine, float* out,
                                        int32_t max_points);

/* Copies a single track's waveform over its full recorded length (channel
 * 0..track_count-1). Pair with the track snapshot's position_frames and
 * length_frames. The shape is retained while stopped and cleared when its
 * take is removed. While a take records, the buckets hold the take so far
 * (capture_viz_points of them, #1936); when it closes they are mapped onto
 * the loop, and playback rewrites each as the playhead passes it. */
LE_EXPORT int32_t le_engine_read_track_visual(le_engine* engine,
                                              int32_t channel, float* out,
                                              int32_t max_points);

/* Reads where the notes of track [channel]'s loop are, for the marks of the
 * Quantize foot mode (SEG-306): up to `max_notes` pairs in `out`, each the
 * place a note was played and the place it is heard now, both 0..1 of the
 * loop, in the order played. A note is heard where it was played unless the
 * copy that sounds has its notes moved. Returns how many notes the loop has,
 * which may be more than `max_notes`, LE_ERR_NOT_READY while they are being
 * looked for (ask again) or with no loop to look in, or LE_ERR_INVALID.
 * Looking runs in the background, and only for a track that is asked about. */
LE_EXPORT int32_t le_engine_read_loop_notes(le_engine* engine, int32_t channel,
                                            float* out, int32_t max_notes);

/* Name of the active duplex/playback device, or "" if not running. The returned
 * pointer is owned by the engine and valid until the next start/stop. */
LE_EXPORT const char* le_engine_device_name(le_engine* engine);

/* Posts a command into the engine's SPSC ring (drained by the audio thread).
 * Returns LE_OK, LE_ERR_NOT_RUNNING, or LE_ERR_INVALID (ring full / bad args).
 */
LE_EXPORT int32_t le_engine_post_command(le_engine* engine, int32_t code,
                                         int32_t arg_i, float arg_f);

/* Measures the round trip of one chosen path (#1270 Part 2): a 10 ms, 1 kHz
 * burst at `amplitude` on hardware output `output` only (every other output
 * reads 0.0 while it plays), timed on hardware input `input`, or on the
 * interface's loopback channels for LE_LATENCY_LOOPBACK_INPUT. `request` is
 * the caller's id, echoed in le_snapshot.latency_request with every state of
 * this measurement. While it runs the harness owns the output and the
 * transport does not advance. DONE sets the record offset; TIMEOUT and
 * CANCELLED leave it unchanged. A request that arrives while a track records
 * or overdubs is CANCELLED and plays nothing. A stop during the window ends it
 * CANCELLED.
 *
 * A request's last state is not kept: a start publishes IDLE under it, and a
 * restored offset (LE_CMD_SET_RECORD_OFFSET) publishes DONE under request 0,
 * either of which can land before a poll reads the CANCELLED a stop left. So
 * a caller treats IDLE under its own request, another request id in the word
 * once its own MEASURING has been seen, or the device leaving as the end of
 * its measurement, and bounds the wait with a timeout of its own (a stop and
 * reopen can also drop the request before it is applied).
 *
 * Returns LE_OK; LE_ERR_INVALID for an output not below the device's output
 * count, an input neither below its input count nor LE_LATENCY_LOOPBACK_INPUT
 * (or the loopback input with no loopback channels), or an amplitude outside
 * (0, 0.5]; LE_ERR_NOT_RUNNING when not configured. */
LE_EXPORT int32_t le_engine_measure_latency_path(le_engine* engine,
                                                 int32_t output, int32_t input,
                                                 float amplitude,
                                                 uint32_t request);

/* Cancels the measurement `request` started: it publishes CANCELLED and the
 * output falls silent. A cancel for another request is ignored. Returns LE_OK
 * or LE_ERR_NOT_RUNNING / LE_ERR_INVALID as a post does. */
LE_EXPORT int32_t le_engine_cancel_latency(le_engine* engine, uint32_t request);

/* ---- looper control (per channel) ---- *
 * These post ring commands targeting track `channel` (0..track_count-1).
 * le_engine_record additionally takes the one-level undo snapshot on the calling
 * thread when it begins an overdub (the track is read-only on the audio thread
 * at that moment), so the audio callback only performs an O(1) buffer swap to
 * undo — never a copy. */
LE_EXPORT int32_t le_engine_record(le_engine* engine, int32_t channel);
LE_EXPORT int32_t le_engine_stop_track(le_engine* engine, int32_t channel);

/* How le_engine_stop_track_when stops a track (SEG-201). */
typedef enum le_stop_when {
  LE_STOP_NOW = 0,
  LE_STOP_END = 1,  /* at the end of the pass it plays */
  LE_STOP_FADE = 2, /* after fading out */
} le_stop_when;

/* Stops track `channel` alone (SEG-201). `when` is a le_stop_when; `seconds`
 * is the fade-out's time from full level and is read with LE_STOP_FADE only.
 * The track's own Fade is untouched: it comes back once the track is silent.
 * A second call while the stop waits stops the track now, and
 * le_engine_play calls it off. A track whose Play waits stays stopped.
 *
 * A first take or an overdub ends first, on its record-timing grid when it
 * has one; an overdub stopped with LE_STOP_END records to the end of its
 * pass. A take stops there whatever `when` says. A running count-in is
 * cancelled instead.
 *
 * `last` says that no other track is heard. A stop that then lands at once
 * stops the whole rig: every track that runs, and what was about to start. One
 * that waits stops `channel` alone, and a stop on a track that does not run
 * stops nothing else.
 *
 * In Sync a stop of the running primary track is always one of the whole rig,
 * on one frame: every track that runs when it lands, one started since the
 * call included, but for those a le_engine_play or le_engine_record called off
 * meanwhile. A call on the primary calls all of it off. A track
 * stopped alone stays stopped when a later start brings a stopped rig back.
 *
 * LE_ERR_NOT_READY while le_engine_undo holds the undo of a clear on any
 * track: a stop of the whole rig would miss the take that is about to
 * return. */
LE_EXPORT int32_t le_engine_stop_track_when(le_engine* engine, int32_t channel,
                                            int32_t when, float seconds,
                                            int32_t last);
/* The Rec-mode Stop's mute (#1773): the next mute of each of track
 * `channel`'s lanes, if it lands while the track is stopped and the lane was
 * unmuted, leaves the lane's tail ringing: the gate stays open, so the Post
 * tail the Stop set ringing drains while the track reports muted. The gate
 * closes (with the usual mute fade) as soon as the track runs again. Post
 * it before the Stop and the mutes; any other mute gates as it always has.
 * The performance render does not follow it: a spared tail is absent from
 * the rendered stems.
 *
 * `following` is how many commands the caller posts right after it (its
 * stops and its mutes). The call reserves room for all of them: the control
 * thread is the ring's sole producer, so once this admits, they fit. When
 * the ring cannot hold this command and `following` more, nothing is posted
 * and it returns LE_ERR_NOT_READY, so the caller refuses its whole sequence
 * rather than leave half of it applied. LE_ERR_INVALID for a bad channel or
 * a negative `following`. */
LE_EXPORT int32_t le_engine_spare_tail(le_engine* engine, int32_t channel,
                                       int32_t following);
/* In Song (#1077, #1323) Play is a section request: with nothing sounding
 * it starts the stopped section alone from its beginning; while another
 * section sounds (plays, overdubs or records) it waits for that section's
 * next lap edge (le_snapshot.song_queued_track), then stops the sounding
 * section and starts the target from its beginning on the next sample.
 * Band does the same for a section (a track not marked rhythm) while another
 * section sounds, landing on the shared loop's next top in phase with it.
 * Requesting the waiting target again, or a playing section, cancels the
 * request, whatever its kind; another request replaces it. A capture on any
 * other section refuses it. Count-in launches keep their own rules. Other
 * modes play at once.
 *
 * le_engine_record follows the same rule for an empty or stopped Song
 * section (or Band section) while another section sounds: the Record waits
 * as a deferred arm (pending_trigger 3) and starts the take, or an overdub
 * (from the section's top in Song, in phase with the primary in Band), at
 * the handoff. A second Record on it cancels;
 * a Record on a section waiting to play turns that request into a Record.
 * Overdub and finish on the sounding section stay immediate. */
LE_EXPORT int32_t le_engine_play(le_engine* engine, int32_t channel);
/* Track start: Aligned (SEG-201). As le_engine_play, but the stopped track
 * plays from its own beginning, and on a running shared loop it waits for
 * that loop's next top (le_track_snapshot.transport_wait). It starts at once
 * where there is no top to wait for: on a held rig, whose other tracks start
 * with it, also from their beginnings, and in Free. Song's sections start
 * from the top as it is. A Band section waits for a sounding one as in
 * le_engine_play, and lands from its beginning. A second Play calls the wait
 * off, as do a Record, a Stop and le_engine_cancel_arm. */
LE_EXPORT int32_t le_engine_play_aligned(le_engine* engine, int32_t channel);
LE_EXPORT int32_t le_engine_clear(le_engine* engine, int32_t channel);
/* Clear that leaves a restore point: identical to le_engine_clear, except the
 * track's history survives with a LE_HIST_CLEAR entry pushed on top, so the next
 * le_engine_undo puts the take back — content, length, multiple, state, mutes,
 * and the master grid if this clear reset it — with the erased take's overdub
 * layers still peelable beneath it. le_engine_redo then re-clears.
 *
 * Use this for a USER clear. le_engine_clear stays the destructive one, and must
 * remain so for its two non-user callers: session load, and the internal clear
 * le_engine_record posts to redefine the grid when recording onto an otherwise-
 * empty looper (which would otherwise leave a bogus restore point on every take).
 *
 * The restore point is dropped — and this decays to a plain clear — when the
 * track has nothing to restore (already empty / zero length), when a fresh
 * recording on this track overwrites the live slot it names, or when the pool
 * runs out of room for it. `undo` is never a promise, only an offer. */
LE_EXPORT int32_t le_engine_clear_undoable(le_engine* engine, int32_t channel);
/* Undo on track [channel]: peels the most recent overdub pass, restores a
 * cleared take, or empties the track past its base take (redo-ably). During
 * a capture (accepted design, slice 2):
 *   - OVERDUBBING: the pass punches out now (not at the grid) and the layer
 *     it was writing is peeled as soon as it retires, so the track plays its
 *     pre-pass audio; redo puts the partial pass back without resuming the
 *     capture. A pass that had written nothing peels the previous layer.
 *   - RECORDING: the take is cancelled — finalized at its captured length
 *     (a defining take still establishes the grid it would have) and held
 *     for redo while the track reads EMPTY; redo plays it immediately
 *     (LE_CMD_CANCEL_TAKE / LE_EVT_TAKE_CANCELLED).
 * A user clear (le_engine_clear_undoable) on a capturing track freezes the
 * take STOPPED at the clear and keeps it restorable the same way. An undo
 * that reaches the engine while the take is already ending (a finalize that
 * landed in the same block) is declined: the take stays as it finalized.
 * Restoring completed audio returns LE_ERR_MODE_MISMATCH when it would not
 * fit the current mode/clock, or LE_ERR_NOT_READY while its required report
 * or preceding clock changes are pending. Neither refusal changes history,
 * audio, mutes, or transport; retry after an explicit compatible mode choice
 * or after pending work settles.
 * The exception is the track's own le_engine_clear_undoable, unless it froze a
 * capture: an undo right behind it is held until the callback has applied the
 * clear, and returns LE_OK. Until then what would lose the take or act before
 * it is back returns LE_ERR_NOT_READY. On the track: an undoable clear, a redo,
 * a stop, a mute. On any track: a play, a record that starts a capture,
 * le_engine_stop_track_when, a tempo or a tap, a time signature,
 * le_engine_set_sync_tempo, le_engine_scale_loop_bars, a length edit that
 * re-clocks the loop. le_engine_crown_primary refuses the track as it does any
 * still busy, and after le_engine_cut_sound the take comes back stopped. A held
 * undo the mode or a sibling's defining take refuses by then is dropped, and
 * the next undo still restores the take. le_engine_commands_settled is 0 while
 * an undo is held. */
LE_EXPORT int32_t le_engine_undo(le_engine* engine, int32_t channel);
/* Projects the selected channels' next undo (redo = 0) or redo (redo = 1)
 * in ascending channel order without consuming history or posting commands.
 * Returns LE_OK when the resulting recovered spans fit the current mode and
 * clock, LE_ERR_MODE_MISMATCH when they do not, or LE_ERR_NOT_READY while a
 * selected recovery length or an earlier clear/mode/crown/defining-record
 * command is pending, including a sibling cancellation that may establish
 * the shared clock.
 * Invalid handles, masks, or redo values return LE_ERR_INVALID; an engine
 * that is not configured returns LE_ERR_NOT_RUNNING. An empty mask is valid.
 * A group must preflight its whole mask before executing members in ascending
 * order. On either refusal the caller must leave the entire group untouched.
 * Free/Song accept arbitrary completed spans once pending work settles. */
LE_EXPORT int32_t le_engine_history_mode_gate(le_engine* engine,
                                              uint32_t channels, int32_t redo);

/* Whether the NEXT le_engine_undo on `channel` would restore a cleared take
 * (1) rather than peel an overdub layer or empty the track (0). Also 0 for an
 * invalid channel or a stopped engine.
 *
 * For a host that has to put back state the engine does not own — the take's FX
 * chains, say. Ask BEFORE undoing: afterwards the answer describes the next tap,
 * not the one just made. Deriving it from a snapshot instead would race — the
 * snapshot publishes a_state, which does not flip until the audio thread applies
 * the restore, whereas this reads the control thread's own history stack and is
 * exact the moment it returns. */
LE_EXPORT int32_t le_engine_undo_restores_clear(le_engine* engine,
                                                int32_t channel);
/* Whether a user clear on a capturing track has frozen the take and its
 * restore point is still to be filed (1) — the next le_engine_undo_restores_
 * clear answer will be 1 once the audio thread's report lands. 0 otherwise,
 * for an invalid channel or a stopped engine. A host grouping clears asks
 * this beside le_engine_undo_restores_clear to know which tracks the clear
 * can give back. */
LE_EXPORT int32_t le_engine_clear_restore_pending(le_engine* engine,
                                                  int32_t channel);
/* Whether a command that empties `channel` (a Clear, an Undo of its only take,
 * a cancelled take, a Redo of a Clear) is posted and the audio thread has not
 * applied it yet (1). The snapshot still shows the take then. 0 otherwise, for
 * an invalid channel or a stopped engine. */
LE_EXPORT int32_t le_engine_empty_pending(le_engine* engine, int32_t channel);
/* Whether the NEXT le_engine_redo on `channel` re-applies a clear that an
 * undo took back (1) rather than re-stacking an overdub layer or
 * resurrecting an undone-to-empty track (0). The redo twin of
 * le_engine_undo_restores_clear, for the same host bookkeeping. */
LE_EXPORT int32_t le_engine_redo_reclears(le_engine* engine, int32_t channel);
LE_EXPORT int32_t le_engine_redo(le_engine* engine, int32_t channel);
/* Removes the newest overdub layer as one history entry (#1164): the pre-pass
 * image becomes live, the removed image is kept for le_engine_undo, and the
 * Redo branch is dropped. Never touches the original take: Peel consumes the
 * topmost overdub layer reachable through earlier peels only, so the deepest
 * layer (the pre-first-overdub image) is swapped in but never consumed, and
 * any non-overdub history above the layers (a clear, a length edit)
 * blocks it. Undo of a Peel restores the layer; Redo re-peels. A synchronous
 * control-thread swap like the in-track undo: no command, no receipt.
 * LE_ERR_INVALID when no overdub layer can be peeled (none remain, the track
 * is empty or cleared, or the newest edit is not an overdub); LE_ERR_NOT_READY
 * while the track captures, drains a layer, or has a pending state command,
 * cancel, Clear report or Count-in launch — never queued, nothing mutated. */
LE_EXPORT int32_t le_engine_peel(le_engine* engine, int32_t channel);
LE_EXPORT int32_t le_engine_set_track_volume(le_engine* engine, int32_t channel,
                                             float volume);
LE_EXPORT int32_t le_engine_set_track_mute(le_engine* engine, int32_t channel,
                                           int32_t muted);

/* Routes track `channel`'s record sources to the input channels set in `mask`
 * (a bitmask; bit c => hardware input channel c). Selected inputs are averaged
 * into the track's mono buffer. Bits beyond the negotiated input-channel range
 * are ignored. */
LE_EXPORT int32_t le_engine_set_input_mask(le_engine* engine, int32_t channel,
                                           int32_t mask);

/* Routes track `channel`'s playback to the output channels set in `mask` (a
 * bitmask; bit c => hardware output channel c). Bits beyond the negotiated
 * output-channel range are ignored. */
LE_EXPORT int32_t le_engine_set_output_mask(le_engine* engine, int32_t channel,
                                            int32_t mask);

/* ---- multi-lane recording ---- *
 * A track owns up to LE_MAX_LANES lanes; each records one hardware input into
 * its own clean mono buffer (never merged with sibling lanes) and plays back
 * through its own routing/volume/mute. All lanes of a track share one
 * transport (record/stop/play/clear/undo are track-addressed and fan out to
 * every active lane) and one undo span. The track-addressed setters above
 * (volume/mute/input/output mask) operate on lane 0 for backward
 * compatibility. */

/* Internal structural count command. Valid count is 1..LE_MAX_LANES.
 * Allocates only newly needed inactive buffers on the control thread and
 * queues activation; LE_OK means accepted, not published. Await commandsSettled
 * before depending on the count or importing. A prior count command retains
 * its buffer lifetime through the end of the callback block. Shrinking refuses
 * recoverable lanes. A track with a Bounce still to land refuses any count
 * (LE_ERR_INVALID), also once the commands settled. Retained routing and
 * effects remain attached to their lane identities. User routing edits use the
 * atomic mix transaction instead. */
LE_EXPORT int32_t le_engine_set_lane_count(le_engine* engine, int32_t channel,
                                           int32_t count);

/* Routes lane [lane] of track [channel] to record from hardware input
 * [input_channel] (-1 = record nothing). Bits beyond the negotiated input range
 * or loopback-excluded channels record silence. */
LE_EXPORT int32_t le_engine_set_lane_input(le_engine* engine, int32_t channel,
                                           int32_t lane, int32_t input_channel);

/* Routes lane [lane] of track [channel]'s playback to the output channels set
 * in [mask] (bit c => output channel c). Bits beyond the output range are
 * ignored. */
LE_EXPORT int32_t le_engine_set_lane_output(le_engine* engine, int32_t channel,
                                            int32_t lane, int32_t mask);

/* Sets lane [lane] of track [channel]'s playback gain, clamped to
 * 0..LE_MAX_GAIN (2.0, +6.02 dB headroom above unity). */
LE_EXPORT int32_t le_engine_set_lane_volume(le_engine* engine, int32_t channel,
                                            int32_t lane, float volume);

/* A mute sent by Stop in Record mode (le_engine_set_lane_mute). */
#define LE_LANE_MUTE_STOP 2

/* Mutes or unmutes lane [lane] of track [channel]. [muted] is 0, 1, or
 * LE_LANE_MUTE_STOP: the same mute, marked as the one Stop in Record mode
 * sends. It silences the loop, and an input heard through the track's effects
 * (le_engine_set_track_monitor_through) goes on being heard. The mark ends
 * with the mute, or when the lane is muted again with 1; a lane that is muted
 * already does not take it. */
LE_EXPORT int32_t le_engine_set_lane_mute(le_engine* engine, int32_t channel,
                                          int32_t lane, int32_t muted);

/* When a track's own effects are heard on the inputs it records
 * (le_engine_set_track_monitor_through). */
#define LE_MONITOR_THROUGH_OFF 0       /* never: the default */
#define LE_MONITOR_THROUGH_ARMED 1     /* while it is armed, waits or records */
#define LE_MONITOR_THROUGH_RECORDING 2 /* while it records or overdubs */

/* Sets when the inputs track [channel] records are heard through its own
 * effect chain (SEG-125): [mode] is one of LE_MONITOR_THROUGH_*. While they
 * are, an input's signal runs through the input's effects as always, then
 * joins the track's loop ahead of the track's effects, at the levels the take
 * plays back at, and leaves its ordinary path. Recordings do not change.
 *
 * One track at a time: a recording track, by its own setting (Off means
 * none); otherwise the armed track (le_engine_set_armed_track) on ARMED;
 * otherwise the lowest track waiting to record on ARMED. A track without a
 * running effect, or one that cannot be heard (muted other than by
 * LE_LANE_MUTE_STOP, soloed away, faded out, or routed to no enabled output),
 * leaves the inputs on their ordinary path, and a monitor that is off or muted
 * stays silent. Every change fades over ~10 ms.
 *
 * Takes effect on the next block (a direct store, so it works while stopped);
 * reset to OFF by (re)configure. */
LE_EXPORT int32_t le_engine_set_track_monitor_through(le_engine* engine,
                                                      int32_t channel,
                                                      int32_t mode);

/* The armed track: the one selected in Record mode, which the caller knows and
 * the engine does not. -1 for none, the default and what (re)configure resets
 * it to. A direct store. */
LE_EXPORT int32_t le_engine_set_armed_track(le_engine* engine, int32_t channel);

/* Tells the engine that monitor input [input] is heard only While recording.
 * It matters only for an input that a track with
 * le_engine_set_track_monitor_through on records: the engine then opens and
 * closes the input itself, over ~10 ms, instead of following
 * le_engine_set_monitor_input. It is open while a track that records it waits
 * for its first frame (not during a count-in) or records. A direct store;
 * reset to 0 by (re)configure. */
LE_EXPORT int32_t le_engine_set_monitor_while_recording(le_engine* engine,
                                                        int32_t input,
                                                        int32_t on);

/* Sets lane [lane] of track [channel]'s pan, -1 (left) .. 1 (right), 0 centre
 * (accepted design, slice 3). A lane's output is a stereo pair (mono content
 * reads as an equal pair until a stereo effect spreads it); the pan scales
 * that pair before le_fx_route places it, with a unity-centre balance law:
 * the near side stays at unity and the far side falls on a quarter-sine
 * (left = cos(max(pan, 0) * pi/2), right = cos(max(-pan, 0) * pi/2)). Centre
 * is therefore bit-identical to an unpanned lane, and hard left is the left
 * output alone. A single masked output receives the (l + r) / 2 mid as
 * before, so pan on a mono route is a plain attenuation. Applied on the
 * legacy per-lane route and on the summed track bus alike; the loop-stage
 * wet cache stores the unpanned render, so a pan change never invalidates
 * it. Reset to centre by (re)configure, like volume; remembered and
 * re-applied by the caller. */
LE_EXPORT int32_t le_engine_set_lane_pan(le_engine* engine, int32_t channel,
                                         int32_t lane, float pan);

/* Solos or un-solos track [channel] (accepted design, slice 3). While any
 * track is soloed, only soloed tracks route to the outputs; every other
 * track's lanes keep playing (their chains keep running, their meters keep
 * reading the dry content) but route nothing, exactly as a muted lane does.
 * Independent of mute: a soloed muted track is still silent, and clearing
 * every solo leaves the mutes as they were. Monitors are not tracks and are
 * unaffected. Reset by (re)configure. */
LE_EXPORT int32_t le_engine_set_track_solo(le_engine* engine, int32_t channel,
                                           int32_t solo);

/* Sets hardware input [input]'s capture trim (accepted design, slice 3):
 * a linear gain, default 1, applied to the sample a lane RECORDS from that
 * input and to what the Harmonizer's Auto mode hears its chord in (SEG-85),
 * and to nothing else — the monitor path, the input meters, the clip
 * detector, the sound-activated trigger and the tuner all read the
 * untrimmed raw device input. Clamped to 0..LE_MAX_INPUT_TRIM. Takes effect
 * on the next block (a direct store, so it works while stopped); reset to 1
 * by (re)configure. */
LE_EXPORT int32_t le_engine_set_input_trim(le_engine* engine, int32_t input,
                                           float gain);

/* Copies lane [lane] of track [channel]'s snapshot into *out. Out-of-range
 * channels/lanes yield an empty lane. No-op if either pointer is NULL. */
LE_EXPORT void le_engine_get_lane(le_engine* engine, int32_t channel,
                                  int32_t lane, le_lane_snapshot* out);

/* Sets the record-offset latency compensation in frames (clamped >= 0). */
LE_EXPORT int32_t le_engine_set_record_offset(le_engine* engine,
                                              int32_t frames);

/* Cancels track [channel]'s pending record arm, whatever armed it — the
 * quantized loop-top arm, the signal-triggered (auto-record) arm, or a Song
 * or Band Record waiting for the handoff. No-op (LE_OK) when the track is
 * not armed.
 *
 * Returns LE_OK only when the cancel actually reached the audio thread. The
 * disarm rides the command ring, so it can be refused (a full ring behind
 * stalled callbacks, or an engine that is not configured) — and a caller that
 * needs "nothing fires later" must treat that as the arm still being live,
 * not as a cancel.
 *
 * This is the UNCONDITIONAL cancel. le_engine_record also cancels an arm, but
 * only as the second half of a press: it must first match the arm's trigger
 * (a foreign trigger is rejected with LE_ERR_INVALID rather than swallowed)
 * and its cancelling branches are gated on the conditions that created the arm
 * still holding — with the transport parked, or quantize since turned off, the
 * same call falls through and STARTS a capture instead. A caller that means
 * "make sure nothing fires later" — the app's FX-mode entry, which hands the
 * user a surface with no transport controls — needs this, not that. */
/* Explicit transport intents, resolved atomically by the callback. Rec Stop
 * cancels the shared launch cohort/grace, otherwise finishes only an actual
 * cursor capture with normal Record timing. It never acquires a new take.
 * Cancel Count-in touches only that cohort/grace, never ordinary arms or an
 * older running capture. Both report queue/admission refusal synchronously. */
LE_EXPORT int32_t le_engine_stop_record_control(le_engine* engine, int32_t channel);
/* The Rec-mode Stop of the only audible loop (#1782): Stop as
 * le_engine_stop_record_control resolves it, then the transport parks, and
 * the mutes that follow spare the Post tail (le_engine_spare_tail's rule).
 *
 * A playing track parks at once: every track stops, as le_engine_stop_track
 * on each would stop it. So does an overdubbing track whose overdub ends at
 * once; the stop ends the pass. An overdubbing track whose Record timing arms
 * the end for the grid keeps overdubbing to that boundary and parks there,
 * after any other arm that boundary fires. Until then the next mute of each
 * of its lanes waits for the park instead of punching the pass out (a later
 * one punches out as usual), and a second call keeps the arm. Whatever drops
 * the arm (a Record press, a Clear, another track's capture) drops the park
 * with it. A live Count-in is cancelled first, and the park follows. In any
 * other state the call does what le_engine_stop_record_control does.
 *
 * `following` is how many commands the caller posts right after it (the
 * lane mutes): the call reserves room for them as le_engine_spare_tail does,
 * and returns LE_ERR_NOT_READY with nothing posted when they would not fit.
 * LE_ERR_INVALID for a bad channel, a negative `following`, or an arm
 * le_engine_stop_record_control would refuse. */
LE_EXPORT int32_t le_engine_stop_record_park(le_engine* engine,
                                             int32_t channel,
                                             int32_t following);
LE_EXPORT int32_t le_engine_cancel_count_in(le_engine* engine);

LE_EXPORT int32_t le_engine_cancel_arm(le_engine* engine, int32_t channel);

/* Finalizes track [channel]'s live NON-DEFINING recording take NOW,
 * unconditionally — the counterpart to le_engine_cancel_arm above: cancel_arm
 * kills the PENDING (an arm that has not fired), this kills the LIVE (a take
 * already capturing). The finalize is exactly what a quantize-off record
 * press does today — never off-grid: the length rounds UP to whole base
 * loops, the unfilled tail is the digital silence the capture prep wrote,
 * with the stopped-early seam treatment applied — but it skips the quantize
 * deferral, the auto-record arm toggle, and the shared arm machinery
 * entirely, so it can neither arm a take nor cancel (or consume) anyone
 * else's arm, and it never continues into overdub (rec/dub is a record-press
 * meaning; the take settles to PLAYING).
 *
 * Refuses (LE_ERR_INVALID) unless the take is safe to end here:
 * - the track is not RECORDING (EMPTY, PLAYING, OVERDUBBING, STOPPED, or a
 *   parked transport — nothing starts, nothing punches in or out);
 * - the take is the DEFINING one (nothing else holds the grid): ending it
 *   would let this call set the session's bar length mid-gesture, so the
 *   defining take keeps running and the caller falls back to
 *   capture-survives;
 * - the channel still has a live pending arm (any trigger): the arm belongs
 *   to another command and must be retired first (le_engine_cancel_arm) —
 *   finalizing under it would leave it to fire onto the settled loop later.
 *
 * Pending Count-in members are retired explicitly with cancel_arm.
 *
 * Like cancel_arm, LE_OK means the command actually reached the ring; the
 * audio thread re-checks the RECORDING/non-defining precondition on apply,
 * so a state change racing the post degrades to a no-op, never to a start. */
LE_EXPORT int32_t le_engine_finalize_take(le_engine* engine, int32_t channel);

/* ---- tempo grid ----
 * Grid state + locks (A1) and the click + count-in built on them (A2); the
 * musical (subdivision) arm machinery lands in a later part. With every
 * default in place (no tempo ever set, quantize_div off, click mode off,
 * count-in 0) the engine behaves exactly like the tempo-free build.
 *
 * Tempo LOCK (D6): while any track has content AND there is a beat grid
 * (loop_beats > 0) or a tempo that content used, set_tempo /
 * set_time_signature / tap_tempo are accepted but IGNORED by the audio thread
 * (the published state is unchanged). A take or an overdub made while a tempo
 * is set uses it, and so does an armed Record, except one that waits for the
 * external clock. Loops recorded before any tempo was set use none (SEG-278):
 * over them the tempo and the signature change, tap and clear freely, and
 * their audio, length and position stay. A loaded session does not say which
 * takes used its tempo, so all of them did. Undoing or clearing what used the
 * tempo releases the lock, and bringing it
 * back takes it again; the tempo VALUE and its source survive the clear (a
 * derived one goes with the last loop).
 * Follow tempo (#1179 Part 4a, le_engine_set_follow_tempo) lifts the lock for
 * set_tempo and tap_tempo when a following track plays on a beat grid: the
 * change then retimes the recorded tracks (le_snapshot.tempo_follow). */

/* Sets the tempo in denominator-note beats per minute, clamped to 30..300.
 * Sets tempo_source = manual; ignored while the tempo is locked. While it
 * would retime the recorded tracks, a tempo so slow that their loop would
 * pass max_loop_frames is refused with LE_ERR_CAPACITY, nothing posted. */
LE_EXPORT int32_t le_engine_set_tempo(le_engine* engine, float bpm);
/* Restores a session's exact musical tempo and its source while stopped.
 * NONE requires BPM 0; MANUAL/TAPPED/DERIVED require finite BPM in 30..300.
 * EXTERNAL is live clock state and cannot be restored by a session.
 * Invalid arguments return LE_ERR_INVALID; unconfigured engines return
 * LE_ERR_NOT_RUNNING. Sounding/capturing/armed tracks or unacknowledged
 * transport changes return LE_ERR_NOT_READY without posting. The callback
 * rechecks transport before applying. Post after clear settlement and before
 * the new session's mode/crown/import commands. No audio or loop span changes. */
LE_EXPORT int32_t le_engine_restore_tempo(le_engine* engine, float bpm,
                                          int32_t source);
/* Clears the tempo (#1653): BPM 0, tempo_source NONE and no bar grid, so the
 * next defining loop sets the tempo again. Refused exactly while the tempo is
 * locked (D6): a track holds material on a grid or under a tempo, a take or a
 * count-in is under way, or a record is waiting, launching or not yet
 * applied — LE_ERR_NOT_READY, nothing posted. LE_ERR_EXTERNAL_CLOCK
 * while an external clock owns the tempo; LE_ERR_NOT_RUNNING unconfigured;
 * LE_ERR_INVALID for a null handle. The callback rechecks the lock before
 * applying. Not perf-logged: the effect chains' musical time picks up the
 * change through their own anchor (LE_PLOG_FX_TEMPO). */
LE_EXPORT int32_t le_engine_clear_tempo(le_engine* engine);

/* Reads the master loop as twice ([direction] > 0) or half ([direction] < 0)
 * its bars, keeping the audio: the derived tempo doubles or halves with them
 * and is latched as the recorded one, so nothing retimes (#1936, D4). The
 * callback applies it only while the tempo is derived from the loop and not
 * retimed since, no take is recording, no count-in runs, no external clock
 * owns the tempo and the mode has one shared loop (not Free or Song);
 * halving needs an even bar count, and the new tempo must stay inside the
 * grid's range. Anything else leaves the loop as it is. LE_ERR_INVALID for
 * a null handle or a 0 direction. Not perf-logged: no recorded material
 * changes. */
LE_EXPORT int32_t le_engine_scale_loop_bars(le_engine* engine,
                                            int32_t direction);

/* Sets the time signature. Only the 17 Sheeran signatures are valid — x/4 for
 * num 2..7 and x/8 for num 5..15 — anything else returns LE_ERR_INVALID
 * without posting. Ignored while the tempo is locked. */
LE_EXPORT int32_t le_engine_set_time_signature(le_engine* engine, int32_t num,
                                               int32_t den);

/* Registers a tap; two taps set the tempo from their interval (intervals
 * outside the 30..300 BPM window are ignored, so a stale first tap never
 * yields an absurd tempo). Sets tempo_source = tapped on success; taps are
 * ignored entirely while the tempo is locked. A tempo so slow that the loops
 * following it would pass max_loop_frames changes nothing and counts in
 * le_snapshot.tap_tempo_refusals. */
LE_EXPORT int32_t le_engine_tap_tempo(le_engine* engine);

/* Enables/disables loop<->grid sync (default ON). When on, finalizing the
 * DEFINING loop establishes the grid relationship: with a tempo already set
 * (manual/tapped/derived) the loop is rounded to whole beats of the
 * existing grid and the tempo is untouched; with no tempo set (source none)
 * a tempo is derived from the loop per D7 (whole bars in the current
 * signature, BPM in 30..300, nearest 120) and tempo_source becomes derived.
 * The loop's AUDIO length is never altered either way. When off, the loop
 * stays free-form (loop_bars 0, tempo untouched) — the tempo-free behavior. */
LE_EXPORT int32_t le_engine_set_sync_tempo(le_engine* engine, int32_t on);

/* ---- looper mode (B2a; content rules per the accepted design, slice 2) ----
 * The five architectural looper modes (le_looper_mode). Mode is a
 * session-level choice. With recorded audio it changes only when the takes
 * fit the target and the rig is not capturing or waiting on an armed action:
 *   - MULTI needs every populated track to have the shortest one's span
 *     (every Multi track is one loop long, SEG-200);
 *   - SYNC and BAND need every populated track to be 1/2, 1, 2 or 4 times
 *     the primary's span (the Looper X's lengths, SEG-200); the primary is
 *     the crowned track when it holds a take, else the lowest populated
 *     track;
 *   - SONG and FREE take independent spans as they are.
 * After a tempo change that the takes follow (#1179), spans are counted in
 * loops, not frames: one bar recorded at 120 BPM and one at 90 are the same
 * length. Switching between MULTI, SYNC and BAND keeps the tempo and each
 * take's ratio to it, so they stay in time (SEG-209). SONG and FREE have no
 * shared loop: every take plays at its own length there.
 * No take is trimmed, repeated, stretched or padded to fit: an unfit set is
 * refused (LE_MODE_GATE_SPANS). Playing loops are stopped first — the
 * switch itself lands on a stopped rig, so every playhead restarts from the
 * top — and stopped loops stay stopped: the performer starts them again.
 * Mode switching is NOT a pedal action (D4). Persists across configure()
 * exactly like tempo_source: seeded once in le_engine_create, never reset by
 * configure — and untouched by clear-all. */

/* What le_engine_set_looper_mode would do with [mode] right now: one of
 * le_mode_gate (>= 0), or LE_ERR_INVALID for a bad handle/mode and
 * LE_ERR_NOT_RUNNING for an unconfigured engine. Selecting the current mode
 * is always LE_MODE_GATE_OPEN (a no-op). Ask before offering the choice: an
 * LE_MODE_GATE_PLAYING answer is what a "stop loops and switch"
 * confirmation stands for. */
LE_EXPORT int32_t le_engine_looper_mode_gate(le_engine* engine, int32_t mode);

/* The tracks to clear so that the recorded spans fit [mode]: a channel mask
 * (bit c is track c, >= 0), 0 when they fit already, when nothing is
 * recorded, and for SONG and FREE. LE_ERR_INVALID for a bad handle/mode and
 * LE_ERR_NOT_RUNNING for an unconfigured engine.
 *
 * It is the smallest clearing: every recorded track in turn is tried as the
 * base the others are measured against (the shortest take for MULTI, the
 * timing track for SYNC and BAND), and the base that leaves the most takes
 * wins. Of two clearings of the same size, SYNC and BAND keep today's timing
 * track; otherwise the lowest-numbered track the two disagree on is kept, so
 * tracks 0-1 of one length against tracks 2-3 of another clears 2 and 3.
 * Lengths are the effective ones le_engine_looper_mode_gate measures, so the
 * gate stops reading LE_MODE_GATE_SPANS once these tracks are cleared. It
 * only measures: nothing is posted. */
LE_EXPORT int32_t le_engine_looper_mode_unfit(le_engine* engine, int32_t mode);

/* Sets the looper mode (le_looper_mode, 0..4). Values outside the enum
 * return LE_ERR_INVALID without posting. Refused with LE_ERR_INVALID while
 * the gate above reads CAPTURING, QUEUED or SPANS; with PLAYING every
 * playing track is stopped in the same command after callback revalidation; a
 * no-op (LE_OK) for the current mode. Landing on the audio thread, a switch
 * over recorded audio re-clocks the takes for the target: the shared master
 * is established from the shortest take for MULTI or the primary for
 * SYNC/BAND (or goes dormant for SONG/FREE, whose tracks run their own clocks), and each take's multiple or division
 * is re-derived from its unchanged length. Content, layers, history, mutes
 * and lane settings are untouched. */
LE_EXPORT int32_t le_engine_set_looper_mode(le_engine* engine, int32_t mode);

/* Atomically switches mode and replaces every track's future length preset.
 * bars/count obey le_engine_set_track_length_presets. One queued command
 * rechecks the mode gate before stopping playback, switching mode or applying
 * any preset. A refused callback gate leaves all three unchanged; successful
 * enqueue alone is not proof of application. The current mode changes presets
 * only, without stopping playback. Existing PCM and history are untouched. */
LE_EXPORT int32_t le_engine_set_looper_mode_with_presets(
    le_engine* engine, int32_t mode, const int32_t* bars, int32_t count);

/* ---- primary track / Sync + Band (B3/B3b, decisions D16/D18) ----
 * Sync: one primary track; every other track's DEFINING recording is
 * auto-quantized (D16) to one of {1/2, 1, 2, 4} times the primary's
 * established length, rounding down unless the take reached 7/8 of the next
 * (SEG-200) — a multiple (1/2/4) plays like a fixed-multiple track; the
 * half division plays a repeating slice of
 * ITS OWN (shorter) buffer, phase-locked to the primary's loop top. Band
 * layers the SAME primary/multiple-division machinery, plus "section" tracks
 * (every track not marked rhythm, le_engine_set_rhythm_tracks), one sounding
 * at a time, that switch through ordinary Play and Record (#1323). The
 * multiples and divisions are inert until a primary is crowned AND
 * that primary already has an established (single-base-loop) length; until
 * then Sync/Band's non-primary tracks start at the press and round up to 1,
 * 2 or 4 base loops (D16 fallback, SEG-200). */

/* What le_engine_crown_primary would do with [channel] right now: one of
 * le_mode_gate (>= 0), or LE_ERR_INVALID for a bad handle/channel and
 * LE_ERR_NOT_RUNNING for an unconfigured engine. SPANS: another take is not
 * 1/2, 1, 2 or 4 times this one, or starts part-way through it, or this
 * one holds a fraction of a bar.
 * PLAYING is what a "stop and switch" confirmation stands for. OPEN for
 * today's timing track, for a track with no take, and outside Sync/Band. */
LE_EXPORT int32_t le_engine_timing_track_gate(le_engine* engine,
                                              int32_t channel);

/* Crowns [channel] the primary track — the explicit timing handoff (D18).
 * Accepted in every looper mode (the crown persists regardless of mode)
 * though it only gates timing in Sync/Band. There, a track with a take
 * becomes the shared loop: every playing track is stopped and stays stopped,
 * the other takes keep their audio and length and are counted as 1/2, 1, 2 or
 * 4 of it, and the tempo stays. LE_ERR_INVALID, changing nothing, for an
 * out-of-range channel and while the gate above reads CAPTURING, QUEUED or
 * SPANS. There is no "un-crown" call: the engine crowns the first
 * completed take on its own and clears the crown when the session empties
 * (LE_CMD_CROWN_PRIMARY's doc). */
LE_EXPORT int32_t le_engine_crown_primary(le_engine* engine, int32_t channel);

/* Sets Band's rhythm tracks (SEG-203): bit c of [mask] marks track c. They
 * play together under every section; each track left out is a section, one at
 * a time. A setting in every mode, read only in Band, 1 (track 1) by default
 * and kept across configure. It takes effect at the next block, changes no
 * take and starts or stops nothing: a playing track that becomes a section
 * beside another one stops at the next section change. The first completed
 * take times the rig whether it is a section or not. 0 is allowed. */
LE_EXPORT int32_t le_engine_set_rhythm_tracks(le_engine* engine,
                                              uint32_t mask);

/* ---- One Shot (B4, Sheeran manual §5.9.4; every mode since slice 2b) ----
 * "A track plays just once and then stops" — the manual's tool for a
 * non-looping section (an intro/outro, or a one-off sample bed), "particularly
 * useful for playing backing tracks". A per-track boolean, available in all
 * five looper modes (accepted design, Playback & overdub): the track plays
 * to the end of its own lap and stops itself, without stopping other tracks
 * or the shared clock. What "its own lap" means per mode:
 *   - Free/Song: one full turn of the track's OWN clock (le_loop_clock_tick's
 *     boundary return on free_clock; advance_track_clock_frame);
 *   - Multi/Sync/Band: the track's lap is a derived point on the ONE shared
 *     master clock — a k-multiple ends when the master wraps back to the
 *     track's first segment, a Sync/Band division every base/n frames, a
 *     plain 1x take at the master wrap (le_shared_clock_one_shots). A fresh
 *     take already set to Once plays a complete lap before stopping. An
 *     explicit launch after automatic end instead starts that track's audio
 *     at frame zero and plays exactly one pass, even while siblings play.
 *     Its playback origin changes; the shared musical capture clock does not.
 *     Recovery retains shared phase and does not perform this relaunch.
 * Enabling Once during a pass finishes that pass. A record or overdub
 * request queued for the lap end on a Once track wins over the stop: the
 * new pass runs, and Once ends the track at that pass's end. The stop reuses
 * handle_stop's exact PLAYING/OVERDUBBING -> STOPPED transition (pending
 * mutes land the same way a manual Stop press would; an overdub in flight
 * ends its capture and drains/retires normally) and logs a synthetic STOP.
 * A sibling's launch never automatically resumes an ended Once track. */

/* Sets track [channel]'s One Shot flag (0/1). Rejects only an out-of-range
 * channel; accepted and live in every looper mode (see the class doc
 * above). A SETTING, not content: like
 * a_length_preset_bars, it is untouched by clear /
 * undo-to-empty / mode switches — handle_clear's per-track reset
 * (engine_process.c) deliberately does not include it, the same "cleared
 * content starts fresh, configured PREFERENCES survive" split every other
 * per-track setting in this engine already follows. A cleared-then-re-
 * recorded one-shot track is one-shot again on its next take, with no need
 * to re-flag it. */
LE_EXPORT int32_t le_engine_set_one_shot(le_engine* engine, int32_t channel,
                                         int32_t enabled);

/* Updates all selected One Shot flags with one queued command. Bit c in
 * channels selects track c. A zero mask or any bit outside track_count is
 * invalid. A full command ring refuses the entire update without changing
 * any track; accepted updates land together before the next audio block.
 * Per-track default/override provenance remains the caller's responsibility. */
LE_EXPORT int32_t le_engine_set_one_shot_mask(le_engine* engine,
                                              uint32_t channels,
                                              int32_t enabled);

/* ---- MIDI clock (Phase C, decision D15; #1228) ----
 * Send (#1228 Part 6): each attached output (le_engine_attach_midi_out) gets
 * the clock it is set to (le_engine_set_clock_output), written by one native
 * thread. With the Internal source that is Segno's own clock, 24 Timing
 * Clocks to the quarter note on the loop's beats, while a track records,
 * overdubs or plays in Multi, Sync or Band; Song and Free send nothing. The
 * first Timing Clock after Start is the downbeat, and Start goes 1 ms before
 * it. An output that joins while the music runs gets its Start at the next
 * bar line. Times are measured from the sound at the audio output, as far as
 * the audio driver reports it. With an external source the messages that
 * source sends (Timing Clock, Start, Continue, Stop, Song Position) are passed
 * on as they come, in every looper mode, but never to the device they come
 * from.
 *
 * Receive (#1228 Part 2): an external source port (le_engine_attach_midi_input)
 * owns the tempo. The follower runs on the audio thread from the port's
 * timestamped Timing Clock bytes; while SYNCED and the tempo is not locked by
 * recorded content, it writes the session tempo once per beat with
 * LE_TEMPO_SOURCE_EXTERNAL, in the denominator-note unit. Meanwhile
 * le_engine_set_tempo, le_engine_tap_tempo and a non-NONE
 * le_engine_restore_tempo return LE_ERR_EXTERNAL_CLOCK (and the callback
 * ignores any that were already queued). Selecting Internal again keeps the
 * last tempo as MANUAL. */

/* The MIDI outputs one engine can send clock to, and the furthest an offset
 * goes either way. */
#define LE_MAX_MIDI_OUTS 8
#define LE_CLOCK_OFFSET_MAX_MS 10

/* What output `slot` (0..LE_MAX_MIDI_OUTS-1) is sent: `clock` (0/1) for the
 * Timing Clock; `play_stop` (0/1) for Start and Stop as well, which has no
 * effect without `clock`; `offset_ms`, -10 (earlier) to +10 (later), for
 * Segno's own clock (a relayed one goes on at once). An offset changed while
 * the clock runs is reached at 1 ms a beat. Everything is off at first. The
 * setting belongs to the slot: it can be made before an output is attached,
 * and outlives the output and a reconfigure. Turning `clock` off sends the
 * Stop an output is owed. Control thread. Returns LE_OK or
 * LE_ERR_INVALID. */
LE_EXPORT int32_t le_engine_set_clock_output(le_engine* engine, int32_t slot,
                                             int32_t clock, int32_t play_stop,
                                             int32_t offset_ms);

/* Thru: with `enabled` 1, output `slot` repeats every byte that arrives at the
 * input of the same serial port (le_midi_set_serial_port), as it came, while
 * that input is attached (le_engine_attach_midi_input). It gets no clock,
 * Segno's own or a passed-on one, also while the input is not attached: it is
 * sent the Stop it is owed first. For any
 * other output it changes nothing. When Thru ends, by this call or because its
 * input or output is closed or detached, the output is sent pedal up and All
 * Notes Off on the channels it repeated notes or controls of. Belongs to the slot, as
 * le_engine_set_clock_output does. Off at first. Control thread. Returns LE_OK
 * or LE_ERR_INVALID. */
LE_EXPORT int32_t le_engine_set_midi_thru(le_engine* engine, int32_t slot,
                                          int32_t enabled);

/* Selects the tempo source: `source_port` -1 for Internal, or an input port
 * 0..LE_MAX_MIDI_PORTS-1 whose capture is (or will be) attached.
 * `follow_transport` (0/1) and `loss_policy` (le_clock_loss_policy) are
 * stored with it; Follow Play/Stop and the loss policy act from #1228 Parts
 * 4 and 5. Each accepted call is one complete vector: the n-th accepted call
 * carries receipt sequence n, published in le_snapshot.clock_receipt with
 * clock_result once the audio thread has applied or refused it. Returns
 * LE_OK, LE_ERR_INVALID (bad argument), LE_ERR_NOT_RUNNING (unconfigured),
 * or LE_ERR_SYNC_LOCKED when changing the source while a track records,
 * overdubs, is armed or counting in (re-selecting the same source with other
 * settings is allowed). */
LE_EXPORT int32_t le_engine_set_clock_sync(le_engine* engine,
                                           int32_t source_port,
                                           int32_t follow_transport,
                                           int32_t loss_policy);

/* ---- click + count-in (A2, decisions D5/D9) ----
 * The click is a synthesized voice (sine 1000 Hz on beats / 1500 Hz on the
 * bar downbeat, 30 ms linear decay) with its OWN output routing, volume and
 * pan, summed into its masked output channels BEFORE the output buses (slice
 * 3b): a destination's chain, level and mute process it, master gain, the
 * limiter and output metering apply, and a performance capture contains it
 * when it is routed to the captured bus. It is never perf-logged, so stems,
 * the offline master and bounces never contain it. It defaults to NO
 * outputs: nothing sounds until a mask is assigned. */

/* Enqueues one callback-confirmed click mode; capturing refuses, arms do not.
 * One request at a time. Confirm via commands_settled then snapshot receipt.
 * Raw LE_CMD_SET_CLICK_MODE posts are invalid. Sets mode (le_click_mode, 0..3).
 * Values outside the
 * enum return LE_ERR_INVALID. Default off. */
LE_EXPORT int32_t le_engine_set_click_mode(le_engine* engine, int32_t mode);

/* Routes the click to the output channels set in [mask] (bit c => hardware
 * output channel c; bits beyond the negotiated range are ignored). Default 0:
 * the click sounds on no outputs until explicitly routed. */
LE_EXPORT int32_t le_engine_set_click_output(le_engine* engine, int32_t mask);

/* Sets the click volume, clamped to 0..LE_MAX_GAIN (default 1.0). This is the
 * click's only gain stage — master gain and the limiter never touch it. */
LE_EXPORT int32_t le_engine_set_click_volume(le_engine* engine, float volume);

/* Sets the click pan, clamped to -1..1 (default 0). The click is mono; the
 * pan places it in the first masked pair with the unity-centre law of
 * le_engine_set_lane_pan (the near side stays at unity), and further masked
 * channels get the pair's mid, as every routed source does. Centre is
 * bit-identical to an unpanned click. A direct store: works while stopped,
 * persists across configure like the other click settings. NaN is refused. */
LE_EXPORT int32_t le_engine_set_click_pan(le_engine* engine, float pan);

/* ---- backing player (#1200) ----
 * One engine-owned stereo voice played from RAM, independent of the loops:
 * loop Stop, Undo, Clear and mode changes never touch it; Cut sound stops and
 * rewinds it at once. It sums into its masked output channels after the live
 * monitors and the click and BEFORE the output buses, exactly like the click:
 * output FX, level, Mono and mute process it; master gain, the limiter and
 * output metering see it; a performance capture contains it when it is routed
 * to the captured bus. It is never perf-logged, so stems, the offline master
 * and loop takes never contain it.
 *
 * Buffers: le_backing_buffer_from_pcm (and, later, a file decoder) create an
 * interleaved stereo float32 buffer at a given rate, owned by the caller. A
 * successful le_engine_backing_load / _stage_next transfers ownership to the
 * engine; on any refusal the caller still owns it. The engine frees buffers
 * only on the control thread: in le_engine_backing_state (the collect point),
 * before every load or stage, at configure, at reopen and at destroy, never
 * on the audio thread. At most LE_BACKING_MAX_BUFFERS buffers and
 * LE_BACKING_BUDGET_BYTES of PCM are engine-owned at once. A load or stage
 * past either bound reads LE_ERR_NOT_READY while a buffer is in transit (one
 * posted and not yet applied by the callback, or a replaced one still fading
 * out or waiting to be handed back: retry after one block), else
 * LE_ERR_CAPACITY.
 *
 * Handoff protocol. Only the audio thread changes which buffer is loaded or
 * staged: loads, stages and clears travel the command ring in posting order,
 * and an End = Next advance happens inside the callback, so no control-side
 * swap can race it. The callback hands a buffer it will never read again back
 * through one of LE_BACKING_MAX_BUFFERS return slots (release store); the
 * control thread exchanges the slot empty (acquire) before freeing. A return
 * slot always exists for every engine-owned buffer, so a return never fails;
 * should one ever find no free slot, the callback refuses the End = Next
 * advance (stops with LE_BACKING_EV_NEXT_MISSING) rather than lose or
 * overwrite a buffer.
 *
 * Declick: Pause, Stop, a seek while playing, a replace while playing and
 * Clear while playing fade the outgoing sound out over LE_BACKING_RAMP_MS on
 * a second, overlapping voice; a resume or a seek while playing fades the new
 * position in over the same time. A Play from the very start, an End =
 * Repeat wrap and an End = Next continuation are sample-exact and unfaded.
 *
 * Lifetimes: configure frees every buffer; a retained reopen keeps the loaded
 * and staged buffers and returns the transport to Stopped at 0; both bump
 * le_backing_state.epoch. The settings (output mask, level, pan, End) are
 * direct stores seeded once at create and persist across configure, like the
 * click settings. */
#define LE_BACKING_MAX_BUFFERS 4
/* 1.5 GiB: two 15-minute 96 kHz stereo buffers (691 MB each) plus headroom,
 * the backing's share of the appliance memory budget (#1200 plan, M1). */
#define LE_BACKING_BUDGET_BYTES (1536ll * 1024 * 1024)
#define LE_BACKING_RAMP_MS 5

typedef struct le_backing_buffer le_backing_buffer;

/* Copies [frames] interleaved frames of [channels] (1 or 2) at [sample_rate]
 * into a new stereo buffer (mono is duplicated into both sides). Any thread.
 * LE_ERR_INVALID on NULL, frames <= 0, channels outside 1..2, a
 * non-positive rate or any non-finite sample (a NaN or Inf would poison the
 * output-bus FX state for good); LE_ERR_CAPACITY when the allocation
 * fails. */
LE_EXPORT int32_t le_backing_buffer_from_pcm(const float* interleaved,
                                             int32_t frames, int32_t channels,
                                             int32_t sample_rate,
                                             le_backing_buffer** out);
LE_EXPORT int32_t le_backing_buffer_frames(const le_backing_buffer* buffer);
LE_EXPORT int32_t le_backing_buffer_rate(const le_backing_buffer* buffer);
/* Writes [buckets] per-bucket absolute peaks (max of both sides) over the
 * whole buffer into [out]; returns the count written, or LE_ERR_INVALID. */
LE_EXPORT int32_t le_backing_buffer_peaks(const le_backing_buffer* buffer,
                                          float* out, int32_t buckets);
/* ---- the audio-file decoder (#1200; the app's one decoder of audio
 * samples: the backing player, the Library preview and recording recovery
 * all read files here) --
 * Accepted, by our own header check before any decoder sees the file: WAV
 * (RIFF) with 16/24/32-bit PCM or 32-bit float, plain or EXTENSIBLE, and
 * MPEG Layer III. Sources must be mono or stereo, 8-192 kHz, at a rate the
 * converter reaches from every engine rate (44.1, 48, 88.2 and 96 kHz).
 * Everything else is LE_ERR_UNSUPPORTED: 8-bit or 64-bit WAV, ADPCM, mu-law,
 * A-law, RIFX, RF64, BW64, Wave64, AIFF, FLAC (compiled out until #1235),
 * Ogg, MPEG Layer I/II, more channels or another rate. A file that claims an
 * accepted format but is inconsistent (a chunk past the end of the file, a
 * short `fact` chunk, a block align that does not match, a length other than
 * the one stated, a float sample that is non-finite or more than 60 dB over
 * full scale) is LE_ERR_INVALID. No input can make these loop: reads and
 * seeks stay inside the file and stop after a bounded amount of work. Any
 * thread but the audio thread; no engine handle;
 * nothing here touches engine state. */

/* The longest whole file accepted, in seconds of source audio. */
#define LE_BACKING_MAX_SECONDS 900
/* What always stays free (MemAvailable on Linux) for the system and the rest of
 * the app. Whatever needs memory the size of a loop asks first, and so do the
 * sounds of the instruments, which have as much again of their own
 * (engine_memory.h, SEG-300). So this has to cover what everything else takes
 * after those have filled the rest. On the console, the memory in use beside the
 * app grew by up to 573 MB within one run of the app
 * (docs/plan/2026-12-26-fix-loop-memory-limit-plan.md, "The check on the
 * console"). */
#define LE_MEM_RESERVE_BYTES (1024ll * 1024 * 1024)

typedef struct le_backing_decode_info {
  int32_t source_rate;     /* the file's own rate */
  int32_t source_channels; /* 1 or 2 */
  int64_t source_frames;   /* frames decoded, at the source rate */
  int32_t truncated;       /* a bounded read stopped before the end */
} le_backing_decode_info;

/* Decodes [path] into a new stereo buffer at [sample_rate] (mono plays as
 * dual mono), converting the rate with the band-limited offline converter
 * after exact half-band halving for reductions below one half.
 *
 * Whole file (start_frame 0, max_frames 0): refused past
 * LE_BACKING_MAX_SECONDS (LE_ERR_TOO_LONG, before reading when the length is
 * stated), and refused as damaged when it decodes to a length other than the
 * one it states. Bounded read (a preview, a recording part): starts at the
 * first output frame at or after [start_frame] (source frames) and keeps at
 * most [max_frames] output frames, setting info->truncated when the file goes
 * on; its samples are exactly the whole-file decode's at the same positions.
 * A bounded read that starts past the last output frame (the last source
 * frame of a reduction) returns LE_OK with an empty (0-frame) buffer, which
 * the voice refuses to load.
 *
 * Refuses with LE_ERR_CAPACITY when the decode's peak (the source, the
 * planes a halving works on, and the output) would leave less than
 * LE_MEM_RESERVE_BYTES available with every Undo step but the last given up (a
 * whole file: and the room for the sounds of the instruments,
 * engine_memory.h), or an allocation fails. LE_ERR_UNSUPPORTED
 * and LE_ERR_INVALID as above; LE_ERR_INVALID also for bad arguments and a
 * missing or unreadable file. [info] (may be NULL) is filled as far as the
 * file was read. */
LE_EXPORT int32_t le_backing_decode_file(const char* path, int32_t sample_rate,
                                         int64_t start_frame,
                                         int32_t max_frames,
                                         le_backing_buffer** out,
                                         le_backing_decode_info* info);

/* How far a decode or a stretch is, and the way to stop it, for the thread that
 * waits for it (SEG-225: an import shows its progress and has a Cancel). One
 * job watches one call at a time. */
typedef struct le_load_job le_load_job;
LE_EXPORT le_load_job* le_load_job_create(void);
/* Frees [job], which no call may still watch. NULL is a no-op. */
LE_EXPORT void le_load_job_free(le_load_job* job);
/* The share done of the call that watches [job], 0 to 1. Any thread. */
LE_EXPORT float le_load_job_fraction(const le_load_job* job);
/* Stops the call that watches [job], and each one begun later, at its next
 * chunk: it returns LE_ERR_NOT_READY and no buffer. Any thread. */
LE_EXPORT void le_load_job_cancel(le_load_job* job);

/* le_backing_decode_file that [job] (may be NULL) watches. The samples are the
 * same. */
LE_EXPORT int32_t le_backing_decode_watched(
    const char* path, int32_t sample_rate, int64_t start_frame,
    int32_t max_frames, le_load_job* job, le_backing_buffer** out,
    le_backing_decode_info* info);

/* Decodes all of [path] in small chunks, retaining no PCM, to prove it plays
 * and to measure it: fills [info] and [buckets] per-bucket absolute peaks
 * (max of both sides; buckets may be 0). The same refusals as a whole-file
 * decode, minus the memory one; a file it accepts decodes at every engine
 * rate. What an import runs before it keeps a file. [job] (may be NULL)
 * watches it. */
LE_EXPORT int32_t le_backing_probe_file(const char* path,
                                        le_backing_decode_info* info,
                                        float* peaks, int32_t buckets,
                                        le_load_job* job);

/* How long [path] is, for a list of files: fills [info] from the header of a
 * WAV, and by reading an MP3 through, as an MP3 states no length. The header
 * is checked as a decode checks it, and the audio is not: a file it accepts
 * can still be damaged further in, which le_backing_probe_file finds. Refuses
 * with LE_ERR_TOO_LONG past LE_BACKING_MAX_SECONDS. [job] (may be NULL)
 * watches the reading. */
LE_EXPORT int32_t le_backing_measure_file(const char* path,
                                          le_backing_decode_info* info,
                                          le_load_job* job);

/* Stretches [in] to exactly [frames] frames in a new buffer, its pitch
 * unchanged (SEG-225: a file made to fit the loop's tempo). [in] stays the
 * caller's, and [job] (may be NULL) watches it. Any thread but the audio
 * thread; no engine handle.
 *
 * LE_ERR_INVALID on NULL, an empty buffer, or a length more than 16 times
 * longer or shorter. LE_ERR_CAPACITY when the copies it works on would leave
 * less memory free than a whole-file decode has to, or an allocation fails. */
LE_EXPORT int32_t le_backing_buffer_adapt(const le_backing_buffer* in,
                                          int32_t frames, le_load_job* job,
                                          le_backing_buffer** out);

/* The buffer's interleaved stereo float32 samples (frames x 2), for a
 * consumer that copies them (the Library preview). */
LE_EXPORT const float* le_backing_buffer_pcm(const le_backing_buffer* buffer);

/* Frees a buffer the caller still owns. NULL is a no-op. */
LE_EXPORT void le_backing_buffer_free(le_backing_buffer* buffer);

typedef enum le_backing_transport {
  LE_BACKING_STOPPED = 0,
  LE_BACKING_PLAYING = 1,
  LE_BACKING_PAUSED = 2,
} le_backing_transport;

typedef enum le_backing_transport_op {
  LE_BACKING_OP_PLAY = 0,  /* from the position; resume fades in */
  LE_BACKING_OP_PAUSE = 1, /* fade out, keep the position */
  LE_BACKING_OP_STOP = 2,  /* fade out, rewind to 0 */
} le_backing_transport_op;

typedef enum le_backing_end {
  LE_BACKING_END_STOP = 0,   /* stop and rewind (default) */
  LE_BACKING_END_REPEAT = 1, /* wrap to frame 0, no gap */
  LE_BACKING_END_NEXT = 2,   /* continue into the staged buffer, else stop */
} le_backing_end;

typedef enum le_backing_end_event {
  LE_BACKING_EV_NONE = 0,
  LE_BACKING_EV_STOPPED = 1,
  LE_BACKING_EV_REPEATED = 2,
  LE_BACKING_EV_ADVANCED = 3,
  LE_BACKING_EV_NEXT_MISSING = 4,
} le_backing_end_event;

/* Replaces the loaded buffer at the next block: the old one fades out if it
 * was sounding; the new one starts at frame 0, playing when [play] is 1,
 * else Stopped. [item] is the caller's token, reported back in the state.
 * LE_ERR_INVALID: NULL, an empty buffer, a buffer the engine already owns, a
 * rate other than the engine's, or the command ring full. LE_ERR_NOT_RUNNING: not
 * configured. Past LE_BACKING_MAX_BUFFERS or LE_BACKING_BUDGET_BYTES:
 * LE_ERR_NOT_READY while a buffer is in transit, else LE_ERR_CAPACITY (see
 * Buffers above). */
LE_EXPORT int32_t le_engine_backing_load(le_engine* engine,
                                         le_backing_buffer* buffer,
                                         int32_t item, int32_t play);
/* Stages the buffer End = Next continues into (NULL clears the stage). Same
 * ownership and refusals as le_engine_backing_load. */
LE_EXPORT int32_t le_engine_backing_stage_next(le_engine* engine,
                                               le_backing_buffer* buffer,
                                               int32_t item);
/* Unloads the loaded and staged buffers (fading out a sounding one). */
LE_EXPORT int32_t le_engine_backing_clear(le_engine* engine);
/* le_backing_transport_op; a no-op with nothing loaded. */
LE_EXPORT int32_t le_engine_backing_transport(le_engine* engine, int32_t op);
/* Moves the loaded buffer's position to [frame], clamped to its length;
 * playing or paused is kept. A no-op with nothing loaded. */
LE_EXPORT int32_t le_engine_backing_seek(le_engine* engine, int32_t frame);
/* le_backing_end; LE_ERR_INVALID outside the enum. Direct store. */
LE_EXPORT int32_t le_engine_backing_set_end(le_engine* engine, int32_t mode);
/* Output channel bitmask (bit c = hardware output c), default 0 = unrouted.
 * Direct store. */
LE_EXPORT int32_t le_engine_backing_set_output(le_engine* engine,
                                               int32_t mask);
/* Gain, clamped to 0..LE_MAX_GAIN (default 1); NaN refused. Direct store. */
LE_EXPORT int32_t le_engine_backing_set_level(le_engine* engine, float gain);
/* Balance, clamped to -1..1 (default 0) with the unity-centre law; NaN
 * refused. Direct store. */
LE_EXPORT int32_t le_engine_backing_set_pan(le_engine* engine, float pan);

typedef struct le_backing_state {
  uint32_t epoch;      /* bumps at configure and at every reopen */
  int32_t item;        /* loaded buffer's token, -1 none */
  int32_t next_item;   /* staged buffer's token, -1 none */
  int32_t transport;   /* le_backing_transport */
  int32_t position;    /* frames into the loaded buffer */
  int32_t frames;      /* loaded buffer length, 0 none */
  uint32_t end_count;  /* bumps on every end-of-buffer handling */
  int32_t last_end;    /* le_backing_end_event of the latest one */
  int32_t end_mode;    /* le_backing_end */
  uint32_t mask;
  float level;
  float pan;
  float click_pan;
  int32_t owned;       /* buffers the engine owns after this collect */
  int64_t owned_bytes; /* their PCM bytes */
} le_backing_state;

/* Reads the published state (as of the last processed block) and frees every
 * buffer the audio thread has finished with. Control thread. LE_ERR_INVALID
 * on NULL arguments. */
LE_EXPORT int32_t le_engine_backing_state(le_engine* engine,
                                          le_backing_state* out);

/* ---- Library audition voice (#1178) ----
 * One preview voice for the Library's Listen, isolated from the rig. It plays
 * an engine-rate stereo le_backing_buffer once, from frame 0, into every
 * enabled output pair at unity (#1305: left on each pair's first channel,
 * right on its second; a single-channel last pair takes the mid; a channel
 * the output gate disables stays silent), summed AFTER the output-bus loop and BEFORE the master bus: no
 * destination's chain, level or mute touches it, the performance capture
 * (tapped inside the output buses) never contains it, it is never
 * perf-logged, so stems, the offline master and loop takes never contain it,
 * and only the master gain and the limiter shape it. It does not loop.
 *
 * A preview is decoded by the app's one decoder as a bounded read:
 * le_backing_decode_file(path, rate, 0, LE_AUDITION_MAX_SECONDS * rate, ...)
 * keeps the first LE_AUDITION_MAX_SECONDS of a longer file and sets
 * info.truncated.
 *
 * Buffers are the backing player's type and follow its ownership rules: the
 * caller owns a buffer until le_engine_audition_start accepts it; the
 * callback hands back a buffer it will never read again (replaced, stopped,
 * ended, cleared by a performance arm or Cut sound) and the control thread
 * frees it in le_engine_audition_state (the collect point), before every
 * start, at configure, at reopen and at destroy, never on the audio thread.
 * At most LE_AUDITION_MAX_BUFFERS are engine-owned at once, so a start that
 * replaces a playing preview while the one before it is not yet handed back
 * reads LE_ERR_NOT_READY; retry after one block. */
#define LE_AUDITION_MAX_SECONDS 120
#define LE_AUDITION_MAX_BUFFERS 2

/* Starts [buffer] from frame 0 on every enabled output at the next block,
 * replacing a preview already playing (no fade). LE_ERR_INVALID: NULL, a
 * buffer the engine already owns, a rate other than the engine's, more than
 * LE_AUDITION_MAX_SECONDS of frames, no output of the open device enabled,
 * or the command ring full.
 * LE_ERR_NOT_RUNNING: not configured. LE_ERR_ALREADY_RUNNING: a performance
 * capture is armed. LE_ERR_NOT_READY: LE_AUDITION_MAX_BUFFERS already owned.
 * On every refusal the caller still owns the buffer. A start that reaches
 * the callback after a performance arm (posted between the arm and its
 * apply) never sounds: the callback hands the buffer back unplayed. */
LE_EXPORT int32_t le_engine_audition_start(le_engine* engine,
                                           le_backing_buffer* buffer);
/* Silences the preview at the next block (no fade). A no-op when none
 * plays. */
LE_EXPORT int32_t le_engine_audition_stop(le_engine* engine);

typedef struct le_audition_state {
  uint32_t epoch;   /* bumps at configure and at every reopen */
  int32_t frames;   /* the playing preview's length, 0 when none plays */
  int32_t position; /* frames played of it */
  uint32_t outputs; /* output channels it sounded on, 0 when none plays */
  int32_t owned;    /* buffers the engine owns after this collect */
} le_audition_state;

/* Reads the published state (as of the last processed block) and frees every
 * buffer the audio thread has handed back. Control thread. LE_ERR_INVALID on
 * NULL arguments. */
LE_EXPORT int32_t le_engine_audition_state(le_engine* engine,
                                           le_audition_state* out);

/* Enqueues a coherent Count-in/Sound-start pair. Bars must be 0, 1, 2 or 4;
 * sound_start must be 0/1 and cannot be enabled with positive bars. Actual
 * capture refuses, including capture begun earlier in the same callback.
 * Count edits cancel a countdown; positive Count also cancels Sound arms.
 * Sound-on cancels countdowns, Sound-off cancels Sound arms. Restore cancels
 * both. One unpublished request is reserved; raw posts are invalid.
 * Acquire commands_settled BEFORE a synchronous snapshot read to classify its
 * new revision/result; no other mode writer may run between those calls. */
LE_EXPORT int32_t le_engine_set_record_start(le_engine* engine, int32_t bars,
    int32_t sound_start, int32_t edit_kind);

/* ---- track length presets (A6, D17) ----
 * A per-track preset governing the DEFINING (first/master) recording only;
 * a later track's length follows the looper mode (le_effective_multiple).
 * Implements the Sheeran manual's preset x click-mode matrix (song-mode-spec.md §1):
 *   - AUTO (0) + click off: tempo AND bar count are both derived from the
 *     recording (unchanged A1 sync_grid_to_loop path).
 *   - AUTO (0) + click on: bar count only is derived; an already-set tempo is
 *     never re-derived. With NO tempo set, this falls back to deriving both
 *     (the same as click off) — there is nothing else to preserve.
 *   - N bars + click off: the recording proceeds as an ordinary manual take;
 *     on finalize, tempo is derived from recorded-length / N — UNCONDITIONALLY,
 *     even over an existing manual/tapped tempo (the manual's explicit rule for
 *     this preset; distinct from AUTO's D7 "never re-derive" precedence).
 *   - N bars + click on: REQUIRES a tempo already set (source != none) at the
 *     moment recording begins, so frames-per-bar is computable — the defining
 *     recording then auto-finalizes into overdub at exactly N bars' worth of
 *     frames. An early record press before N bars disarms the preset (closes
 *     normally, like AUTO, per D17's general early-press rule). With NO tempo
 *     set at record start, auto-finalize cannot be armed (there is no way to
 *     know how many frames N bars is) — this degrades to the N-bars + click-off
 *     behavior: an ordinary manual take, tempo derived from length / N on
 *     finalize (documented A6 judgment call).
 * In every case the loop's AUDIO length is never altered — only tempo/bars are
 * set to describe it. Requires loop<->grid sync on (le_engine_set_sync_tempo);
 * with sync off the preset is dormant (matches a plain grid-off recording).
 * Preset changes on an already-recorded track are inert until the track is
 * cleared and re-recorded (stored, not retroactively applied). */

/* Sets track [channel]'s length preset: 0 = AUTO, or 1..
 * LE_LENGTH_PRESET_MAX_BARS to fix the defining recording to N bars (see the
 * matrix above). Returns LE_ERR_INVALID for a bad channel/bars, or
 * LE_ERR_CAPACITY when N bars of the CURRENT time signature at the slowest
 * possible tempo (30 BPM) would exceed the engine's max_loop_frames — checked
 * here, before recording starts, so a doomed preset is rejected outright
 * rather than silently failing mid-take. This is a best-effort check against
 * the signature live NOW: nothing locks the signature/tempo between setting
 * the preset and actually recording (no track has content yet, so D6's lock
 * does not apply), so a change in between can still make an N-bars+click-on
 * take's auto-finalize target unreachable. That case is re-guarded with the
 * ACTUAL live grid when recording starts (engine_process.c's
 * le_arm_length_preset_target) — an unreachable target is never armed, so
 * the take degrades cleanly to the click-off derive-from-length path at
 * finalize instead of silently stalling. */
LE_EXPORT int32_t le_engine_set_track_length_preset(le_engine* engine,
                                                     int32_t channel,
                                                     int32_t bars);

/* Replaces all configured tracks' future length presets in one command.
 * count must equal the configured track count and each bars entry must be
 * 0..LE_LENGTH_PRESET_MAX_BARS and pass the single-track capacity rule above.
 * The caller array is copied before return. Invalid/unconfigured/full-queue
 * requests change nothing. The callback rechecks all capacity constraints
 * before applying any entry; existing PCM and capture targets are unchanged. */
LE_EXPORT int32_t le_engine_set_track_length_presets(
    le_engine* engine, const int32_t* bars, int32_t count);

/* Sets the second-press "rec/dub" mode: when enabled, finalizing a recording
 * with a record press continues into overdub instead of playback, except on a
 * take whose length is already set (a later take in Multi, a primary recorded
 * again beside another loop): that one plays. A stop press
 * always ends in playback/stopped. Independent of this setting, a track recorded
 * over an existing master that auto-finishes (reaches its loop length with no
 * press) always continues into overdub, so layering stays live rather than
 * auto-stopping to playback the moment the loop completes. */
LE_EXPORT int32_t le_engine_set_rec_dub(le_engine* engine, int32_t enabled);

/* Whether a free first take's close snaps to the take's own beat (SEG-226,
 * off by default). The takes are the ones the beat analysis hears: the
 * defining take in Multi, Sync or Band with no tempo, tempo sync on, no
 * length preset and no external clock. When the worker has a clear grid and
 * the press lands within a third of a beat (and 300 ms) of a whole beat
 * count of at least two, a late press closes the loop on that beat line and
 * plays on from the frames it passed it by; an early press keeps recording
 * up to the line and closes there. Any other press closes where it landed.
 * A track's snapshot counts each snapped close (take_snaps). With a tempo set
 * this has no say: a take that sets a loop's length then always closes on the
 * nearest beat of that tempo, uncounted, in every looper mode (SEG-321). */
LE_EXPORT int32_t le_engine_set_take_snap(le_engine* engine, int32_t enabled);

/* Sets the global master output gain (clamped to 0..1), applied post-mix to the
 * final output after all tracks/lanes/monitors have summed in. Unity (1.0) by
 * default and after every fresh configure; published in le_snapshot.master_gain.
 */
LE_EXPORT int32_t le_engine_set_master_gain(le_engine* engine, float gain);

/* Arms the chromatic tuner on hardware input `input`, or disarms it with -1.
 *
 * The tuner taps the input BEFORE any lane or effect, which is what tuning
 * wants: the player is tuning the instrument, not the patch. It does not mute,
 * gate, or otherwise touch the signal — the console keeps playing while you
 * tune, and the face says so instead.
 *
 * Results ride the snapshot as `tuner_hz` / `tuner_confidence` /
 * `tuner_input`. Detection is gated on the arm, so disarming (or never arming)
 * costs nothing. */
LE_EXPORT int32_t le_engine_set_tuner_input(le_engine* engine, int32_t input);

/* Silences the live monitors of the inputs in `input_mask` (bit c = input c)
 * for as long as the tuner stays armed — the foot Tuner's temporary mute of
 * the input (or stereo pair) being tuned (#1229).
 *
 * This is NOT le_engine_set_monitor_input_mute: that mute is the player's
 * persistent intent, and this one belongs to the tuner arm. The two are
 * ORed; neither changes the other. Arm the input first: a mask posted while
 * the tuner is disarmed is stored as 0, and every le_engine_set_tuner_input
 * (re-arm, move or disarm) clears it, so a tuning can never leave an input
 * silent behind it. Bits for inputs the device does not have are dropped.
 *
 * Only monitoring changes. Track lanes still record the input, the detector
 * still hears it (it taps before any monitor), and the mask is not
 * perf-logged; a captured monitor stem holds the silence that was heard.
 * Results ride the snapshot as `tuner_mute_mask`. */
LE_EXPORT int32_t le_engine_set_tuner_mute(le_engine* engine,
                                           uint32_t input_mask);

/* Enables/disables the master peak limiter and sets its ceiling (clamped to
 * (0,1], default 0.99). The limiter is applied post master-gain so the summed
 * output of all tracks, overdub layers, and monitoring cannot exceed the ceiling
 * and hard-clip in the driver; below the ceiling it is bit-transparent. OFF by
 * default and after every fresh configure (the host app turns it on). */
LE_EXPORT int32_t le_engine_set_limiter(le_engine* engine, int32_t enabled,
                                        float ceiling);

/* Sets the overdub feedback coefficient (clamped to [0,1], default 1.0). While a
 * track is overdubbing, its existing content at the write head is scaled by this
 * before the new layer is summed in: 1.0 is the classic additive overdub (older
 * layers persist forever and can build toward clipping); below 1.0 decays older
 * layers each pass so the loop self-limits. Applies only during overdub passes,
 * never plain playback. */
LE_EXPORT int32_t le_engine_set_overdub_feedback(le_engine* engine,
                                                 float feedback);

/* Sets track [channel]'s overdub feedback override (accepted design, slice
 * 2b): a negative [feedback] inherits the global coefficient
 * (le_engine_set_overdub_feedback); otherwise the value is clamped to [0,1]
 * and used for this track's overdub passes. Live: a change during a pass
 * reaches the write head through a ~10 ms ramp, never a step, so the
 * retained layer has no level seam. Like the global coefficient, only
 * overdub passes apply it; playback never decays. */
LE_EXPORT int32_t le_engine_set_track_overdub_feedback(le_engine* engine,
                                                       int32_t channel,
                                                       float feedback);

/* Sets chain entry [index] (0..LE_FX_MAX-1) on lane [lane] of track [channel] to
 * [type]. Changing the type resets that entry's DSP state; LE_FX_DELAY lazily
 * allocates the entry's delay line (on this calling thread) and seeds the type's
 * default parameters. Every active entry colors playback in order. This sets
 * the entry's value only; use le_engine_set_lane_fx_count to make entries
 * active. */
LE_EXPORT int32_t le_engine_set_lane_fx(le_engine* engine, int32_t channel,
                                        int32_t lane, int32_t index,
                                        int32_t type);

/* Sets the active chain length on lane [lane] of track [channel] to [count]
 * (0..LE_FX_MAX): only entries [0, count) are processed, in order.
 *
 * [pre_count] (0..count, clamped) splits that order into the take's own
 * processing and what runs after its player. Entries [0, pre_count) are PRE:
 * the loop-stage cache renders exactly them from the lane's dry recording and
 * swaps the result in at a loop boundary, so they are heard as part of the
 * take and a track Stop takes their tails with it. Entries [pre_count, count)
 * are POST: they always run live over whichever source is playing, and their
 * tails drain past a Stop. The recording itself stays dry either way — the
 * print is a rendered copy, never a write back into the take.
 *
 * pre_count travels with count in one command so the audio thread never sees
 * a split naming more Pre entries than the chain has. 0 is the default and
 * means an all-Post chain. */
LE_EXPORT int32_t le_engine_set_lane_fx_count(le_engine* engine, int32_t channel,
                                              int32_t lane, int32_t count,
                                              int32_t pre_count);

/* Sets parameter [param] (0..LE_FX_PARAMS-1) of chain entry [index] on lane
 * [lane] of track [channel] to [value] (clamped to 0..1). The parameter's
 * meaning depends on the entry's le_fx_type. */
LE_EXPORT int32_t le_engine_set_lane_fx_param(le_engine* engine, int32_t channel,
                                              int32_t lane, int32_t index,
                                              int32_t param, float value);

/* Enables/disables chain entry [index] on lane [lane] of track [channel]
 * without losing its type or parameters. Direct atomic publish (no ring
 * command), so it works whether or not the device is running. On the running
 * audio thread the transition is a click-free ~5 ms dry/wet crossfade with NO
 * tail spill on bypass: the disabled entry's wet output — tail included —
 * fades out over the ramp, then the entry renders bit-exact passthrough.
 * Re-enabling resets a built-in entry's DSP state, so stale tails never
 * sound (a hosted plugin keeps its own state and its tail resumes).
 * Entries default to enabled; an ACTUAL type change via le_engine_set_lane_fx
 * re-seeds the flag to 1 (a same-type re-set leaves it untouched), and a
 * slot entering the active window via le_engine_set_lane_fx_count starts
 * enabled. */
LE_EXPORT int32_t le_engine_set_lane_fx_enabled(le_engine* engine,
                                                int32_t channel, int32_t lane,
                                                int32_t index, int32_t enabled);

/* Enables/disables lane [lane] of track [channel]'s WHOLE effect chain in one
 * atomic flip, without touching the per-entry flags (re-enabling restores
 * them). Same contract as le_engine_set_lane_fx_enabled: direct atomic
 * publish, works while stopped, click-free ~5 ms ramp on the running audio
 * thread, no tail spill on bypass, built-in DSP state reset on re-enable.
 * Default enabled. */
LE_EXPORT int32_t le_engine_set_lane_fx_chain_enabled(le_engine* engine,
                                                      int32_t channel,
                                                      int32_t lane,
                                                      int32_t enabled);

/* ---- per-input live monitor ---- *
 * Each hardware input has a SINGLE live-monitor chain: input-level enable gates
 * the whole input, then the live signal runs through one effect chain / routing /
 * volume / mute. An empty chain is the clean (dry) path. The monitored signal is
 * NEVER recorded and is independent of all track state (record/play/overdub), so
 * an input can be monitored whether or not any track is using it. The chain you
 * monitor live is the chain that is snapshot-copied onto a track lane the moment
 * you record into that input (le_engine_record), so a take sounds like what you
 * heard; the copy is a deep copy taken on the control thread (never recorded into
 * the buffer — playback re-applies it), so later input-chain edits do not alter
 * earlier takes. */

/* Enables or disables live monitoring of hardware input [input]. When enabled,
 * the input routes per its own output mask; a loopback-excluded input is never
 * monitored regardless of [enabled]. */
LE_EXPORT int32_t le_engine_set_monitor_input(le_engine* engine, int32_t input,
                                              int32_t enabled);

/* Routes hardware input [input]'s monitor chain to the output channels set in
 * [mask] (bit c => output channel c). Bits beyond the output range are ignored. */
LE_EXPORT int32_t le_engine_set_monitor_input_output(le_engine* engine,
                                                     int32_t input, int32_t mask);

/* Sets hardware input [input]'s monitor output gain to [volume] (clamped to
 * 0..LE_MAX_GAIN, i.e. 2.0/+6.02 dB headroom above unity). The default is 1.0
 * (unity). */
LE_EXPORT int32_t le_engine_set_monitor_input_volume(le_engine* engine,
                                                     int32_t input, float volume);

/* Mutes or unmutes hardware input [input]'s monitor. */
LE_EXPORT int32_t le_engine_set_monitor_input_mute(le_engine* engine,
                                                   int32_t input, int32_t muted);

/* Sets hardware input [input]'s monitor pan, -1..1 (accepted design, slice
 * 3): the same unity-centre balance law as le_engine_set_lane_pan, applied
 * to the monitor's stereo pair after its chain and gain. */
LE_EXPORT int32_t le_engine_set_monitor_input_pan(le_engine* engine,
                                                  int32_t input, float pan);

/* Sets chain entry [index] (0..LE_FX_MAX-1) on hardware input [input]'s monitor
 * chain to [type]. Changing the type resets that entry's DSP state; LE_FX_DELAY
 * lazily allocates the entry's delay line (on this calling thread) and seeds the
 * type's default parameters. Use le_engine_set_monitor_input_fx_count to make
 * entries active. */
LE_EXPORT int32_t le_engine_set_monitor_input_fx(le_engine* engine, int32_t input,
                                                 int32_t index, int32_t type);

/* Sets hardware input [input]'s monitor active chain length to [count]
 * (0..LE_FX_MAX): only entries [0, count) are processed, in order. */
LE_EXPORT int32_t le_engine_set_monitor_input_fx_count(le_engine* engine,
                                                       int32_t input,
                                                       int32_t count);

/* Sets parameter [param] (0..LE_FX_PARAMS-1) of hardware input [input]'s monitor
 * chain entry [index] to [value] (clamped to 0..1). Its meaning depends on the
 * entry's le_fx_type. */
LE_EXPORT int32_t le_engine_set_monitor_input_fx_param(le_engine* engine,
                                                       int32_t input,
                                                       int32_t index,
                                                       int32_t param, float value);

/* Enables/disables hardware input [input]'s monitor chain entry [index] — the
 * monitor twin of le_engine_set_lane_fx_enabled, with the identical contract:
 * direct atomic publish (no ring, works while stopped), click-free ~5 ms
 * dry/wet crossfade on the running audio thread, no tail spill on bypass,
 * built-in DSP state reset on re-enable, default enabled, and an ACTUAL type
 * change via le_engine_set_monitor_input_fx re-seeds the flag to 1. */
LE_EXPORT int32_t le_engine_set_monitor_input_fx_enabled(le_engine* engine,
                                                         int32_t input,
                                                         int32_t index,
                                                         int32_t enabled);

/* Enables/disables hardware input [input]'s WHOLE monitor chain in one atomic
 * flip without touching the per-entry flags — the monitor twin of
 * le_engine_set_lane_fx_chain_enabled, same contract. Default enabled. */
LE_EXPORT int32_t le_engine_set_monitor_input_fx_chain_enabled(le_engine* engine,
                                                               int32_t input,
                                                               int32_t enabled);

/* ---- Track-stage (per-track stereo bus) chain (FX v3 part 1b) ---- *
 * Each track owns ONE Track-stage chain, downstream of its per-lane chains.
 * While the chain is EMPTY (count 0 — the default and the state every
 * existing session loads into) the engine's per-lane routing is bit-identical
 * to the chain never having existed. When non-empty, the track's audible
 * lanes sum into one stereo pair, the chain runs once per frame on it, and
 * the wet result routes via the UNION of those lanes' enabled output masks —
 * a documented behavior change that only occurs when track FX are added to a
 * divergent-mask configuration. Topology keys off emptiness, not enabled: a
 * non-empty but disabled chain keeps the bus topology (the part-1a bypass
 * makes it dry), so an enable stomp toggles DSP, never routing. The chain
 * ticks every frame it is non-empty (delay tails / LFO phase stay continuous
 * over silence) and routes only while some lane is audible.
 *
 * Track/Master chains sit post-capture: they do not affect record alignment,
 * so fx_added_latency_frames (monitored-path record alignment) is unchanged
 * by anything set here. */

/* Sets Track-stage chain entry [index] (0..LE_FX_MAX-1) of track [channel] to
 * [type]. Changing the type resets that entry's DSP state; delay-lined types
 * lazily allocate their buffers on this calling thread and seed the type's
 * default parameters. Use le_engine_set_track_fx_count to make entries
 * active. */
LE_EXPORT int32_t le_engine_set_track_fx(le_engine* engine, int32_t channel,
                                         int32_t index, int32_t type);

/* Sets track [channel]'s Track-stage active chain length to [count]
 * (0..LE_FX_MAX): only entries [0, count) are processed, in order. Count 0
 * (empty) restores the bit-identical per-lane routing path.
 *
 * [pre_count] (0..count, clamped) splits that order the way a lane's does.
 * Entries [0, pre_count) are PRE: the engine renders them over the COMBINED
 * material of the track's parts — each part's dry recording through that
 * part's own chain, at its level, pan and mute, summed — and swaps the result
 * in at the track's loop top, so they are heard as part of the take. Entries
 * [pre_count, count) are POST: always live over whatever is playing, and
 * their tails drain past a Stop. The recordings themselves stay dry; the
 * render is a copy, and every part, overdub layer and undo step survives it.
 *
 * A part's Post entries keep their live tails. A track with part Post or
 * hosted part plugins therefore runs its Pre chain live instead of printing
 * that upstream processing; the cache telemetry reports the obstruction. */
LE_EXPORT int32_t le_engine_set_track_fx_count(le_engine* engine,
                                               int32_t channel, int32_t count,
                                               int32_t pre_count);

/* Sets parameter [param] (0..LE_FX_PARAMS-1) of track [channel]'s Track-stage
 * chain entry [index] to [value] (clamped to 0..1). Direct atomic publish —
 * works whether or not the device is running. */
LE_EXPORT int32_t le_engine_set_track_fx_param(le_engine* engine,
                                               int32_t channel, int32_t index,
                                               int32_t param, float value);

/* Enables/disables track [channel]'s Track-stage chain entry [index] — the
 * bus twin of le_engine_set_lane_fx_enabled, identical contract: direct
 * atomic publish (no ring, works while stopped), click-free ~5 ms dry/wet
 * crossfade on the running audio thread, no tail spill on bypass, built-in
 * DSP state reset on re-enable, default enabled, and an ACTUAL type change
 * via le_engine_set_track_fx re-seeds the flag to 1. Never changes routing
 * topology (see the section doc above). */
LE_EXPORT int32_t le_engine_set_track_fx_enabled(le_engine* engine,
                                                 int32_t channel, int32_t index,
                                                 int32_t enabled);

/* Enables/disables track [channel]'s WHOLE Track-stage chain in one atomic
 * flip without touching the per-entry flags — the bus twin of
 * le_engine_set_lane_fx_chain_enabled, same contract. Default enabled.
 * Disabling yields dry-through-the-bus, NOT a return to per-lane routing —
 * only emptying the chain does that. */
LE_EXPORT int32_t le_engine_set_track_fx_chain_enabled(le_engine* engine,
                                                       int32_t channel,
                                                       int32_t enabled);

/* ---- output buses (accepted design, slice 3b) ----
 * Bus [bus] is the hardware pair (2 bus, 2 bus + 1). After every source has
 * summed onto the outputs (tracks, monitors, the click), each bus runs its
 * chain over its pair, then applies its level (0..1, default 1), Mono (the
 * pair averaged onto both channels; balance then disabled), balance (-1..1,
 * the unity-centre law of le_engine_set_lane_pan: it attenuates one side)
 * and mute (silence; the level is kept). The global master gain and limiter
 * follow. A bus a source is not routed to is untouched by that source.
 * Bus 0's chain is what the app calls the Master insert. All remembered by
 * the caller and reset by (re)configure. */
LE_EXPORT int32_t le_engine_set_output_level(le_engine* engine, int32_t bus,
                                             float level);
LE_EXPORT int32_t le_engine_set_output_mute(le_engine* engine, int32_t bus,
                                            int32_t muted);
LE_EXPORT int32_t le_engine_set_output_mono(le_engine* engine, int32_t bus,
                                            int32_t mono);
LE_EXPORT int32_t le_engine_set_output_balance(le_engine* engine, int32_t bus,
                                               float balance);
/* Bus [bus]'s chain, the bus twin of the Track-stage family: the type
 * change resets that entry's DSP state, buffers allocate on this calling
 * thread, defaults are seeded on an actual change; count clamps to
 * 0..LE_FX_MAX; params and the enable flags are direct stores that work
 * while stopped. While a chain is EMPTY its bus passes bit-identical. FX
 * kernels are strict stereo; a single-channel last bus processes l == r.
 * Post-capture: leaves fx_added_latency_frames untouched. */
LE_EXPORT int32_t le_engine_get_output_fx_snapshot(le_engine* engine,
    int32_t bus, le_output_fx_snapshot* out);
LE_EXPORT int32_t le_engine_set_output_fx(le_engine* engine, int32_t bus,
                                          int32_t index, int32_t type);
LE_EXPORT int32_t le_engine_set_output_fx_count(le_engine* engine, int32_t bus,
                                                int32_t count);
LE_EXPORT int32_t le_engine_set_output_fx_param(le_engine* engine, int32_t bus,
                                                int32_t index, int32_t param,
                                                float value);
LE_EXPORT int32_t le_engine_set_output_fx_enabled(le_engine* engine,
                                                  int32_t bus, int32_t index,
                                                  int32_t enabled);
LE_EXPORT int32_t le_engine_set_output_fx_chain_enabled(le_engine* engine,
                                                        int32_t bus,
                                                        int32_t enabled);

/* Cut all sound (accepted design, slice 3b): see LE_CMD_CUT_SOUND. Posted
 * through the ring; returns LE_ERR_NOT_RUNNING while stopped (nothing
 * sounds then). Every built-in chain's state AND its delay rings clear in
 * the one callback that applies the command, unlike a chain stomp's spaced
 * re-enable clears: deferring a slot means passing it dry, and dry is the
 * wrong output for a fully wet effect. The cost is therefore proportional
 * to the rings actually allocated (one is sample_rate floats per channel),
 * paid once on a deliberate press. A hosted plugin has no reset seam, so
 * its own tail is not cut. */
LE_EXPORT int32_t le_engine_cut_sound(le_engine* engine);

/* Whether capture applies the selected output bus's level and mute (1),
 * or taps after its chain before those controls (0,
 * the default: adjusting the PA during a performance does not alter the
 * saved performance; accepted design, "Follow output volume"). A direct
 * store, frozen into the take at le_perf_arm, so a running take keeps the
 * policy it was armed with; le_snapshot.perf_follow_output publishes the
 * armed take's policy, or the pending one while disarmed. This is a
 * PREFERENCE, not device state: unlike the mix settings it is NOT reset by
 * (re)configure, so a device change or reconnect leaves it as the player
 * set it. */
LE_EXPORT int32_t le_perf_set_follow_output(le_engine* engine, int32_t follow);

/* ---- Loop-stage wet cache (FX v3 part 2) ---- *
 * A background worker renders a stable lane chain's whole loop offline; the
 * audio thread plays the cached stereo result at zero FX CPU and falls back
 * to live processing the same buffer on ANY key change (param edit, enable
 * flip, volume move, content revision bump). The cache is invisible in the
 * signal contract — "when in doubt, play live" — and this surface is
 * log/test-only in v3 (the lane-card debug glyph is a later part [R27]). */

/* Default wet-cache memory budget in bytes (appliance-tuned: ~5 stereo 30 s
 * entries at 48 kHz), for a device at 44.1 kHz. At a higher rate the budget holds
 * as many seconds (SEG-288). */
#define LE_CACHE_DEFAULT_CAP_BYTES (192ll * 1024 * 1024) /* the prints'
     * 64 MiB plus Transpose's source renders (#1179): eight single-lane 30 s
     * tracks at 96 kHz (11.5 MiB each) and one job in flight; sized against
     * the appliance's joint memory table (pitch-time findings document) */

/* Per-lane cache telemetry states (le_lane_cache_info.state). */
typedef enum le_cache_state {
  LE_CACHE_LIVE = 0,            /* no valid entry; playing live */
  LE_CACHE_RENDERING = 1,       /* a render for the current key is in flight */
  LE_CACHE_CACHED = 2,          /* a published entry matches the current key */
  LE_CACHE_FAILED_RETRYING = 3, /* last render failed (e.g. OOM); will retry */
  LE_CACHE_GAVE_UP = 4,         /* permanently live; see `reason` */
} le_cache_state;

/* Why a lane's cache gave up (le_lane_cache_info.reason; NONE otherwise). */
typedef enum le_cache_reason {
  LE_CACHE_REASON_NONE = 0,
  LE_CACHE_REASON_PLUGIN = 1, /* chain hosts a plugin slot: an offline render
                               * would pass it dry, so the lane stays live */
  LE_CACHE_REASON_RENDER_FAILED = 2, /* repeated render failures */
  LE_CACHE_REASON_PART_POST = 3, /* a part Post chain must keep live tails */
  LE_CACHE_REASON_BUDGET = 4, /* a Transpose source render does not fit the
                               * cap; the track plays dry (#1179) */
  LE_CACHE_REASON_FREE_RUNNING = 5, /* the print holds a free-running
                                     * modulator (a chorus or doubler LFO,
                                     * vinyl noise, a degrade's hold), a
                                     * kind on the song's beat (the Pumper,
                                     * Slicer, swept LPF, Mode delay), a
                                     * clock LFO that does not fit the lap
                                     * (#1620), or a kind on the octaver's
                                     * kernel (#1624), which sounds different
                                     * each lap */
} le_cache_reason;

/* Snapshot of one lane's cache state (le_engine_get_lane_cache). */
typedef struct le_lane_cache_info {
  int32_t state;      /* le_cache_state */
  int32_t reason;     /* le_cache_reason (meaningful when state == GAVE_UP) */
  int32_t engaged;    /* 1 while the audio thread is playing cached (racy
                       * telemetry read of an audio-thread-local flag) */
  int32_t entry_frames; /* published entry length in frames (0 = none) */
  int32_t renders;    /* completed renders for this lane (cache-hot asserts) */
  uint32_t audio_rev; /* the track's current content revision [R1] */
} le_lane_cache_info;

/* Fills [out] with lane [lane] of track [channel]'s cache telemetry. Control
 * thread; also drains events / runs a scheduler tick first, so polling this is
 * enough to drive the cache forward in a device-free test. */
/* The whole-track Pre print's telemetry (slice 3e): the lane query's twin,
 * one per track. `reason` is where the engine says WHY a track's Pre run is
 * running live rather than printed — a part carrying a Post entry (the print
 * would have to bake it, and a baked tail cannot drain past a Stop), a hosted
 * plugin, a budget that does not fit, a render that failed. Log/test-only in
 * v3, like the lane query. */
LE_EXPORT int32_t le_engine_get_track_cache(le_engine* engine, int32_t channel,
                                            le_lane_cache_info* out);

LE_EXPORT int32_t le_engine_get_lane_cache(le_engine* engine, int32_t channel,
                                           int32_t lane,
                                           le_lane_cache_info* out);

/* Fills out[channel * LE_MAX_LANES + lane] for EVERY lane of every active
 * track behind a single drain + scheduler tick — the batch form of
 * le_engine_get_lane_cache for a poller that wants all lanes at once. The
 * per-lane accessor costs a full drain per call, so an 8-track poll through it
 * runs 16-32 control-thread sweeps per tick; this runs exactly one (#418).
 * [capacity] is the number of le_lane_cache_info slots at [out] and must be at
 * least track_count * LE_MAX_LANES (LE_MAX_TRACKS * LE_MAX_LANES always
 * suffices). Returns the number of slots filled, or LE_ERR_INVALID. Control
 * thread. */
LE_EXPORT int32_t le_engine_get_all_lane_caches(le_engine* engine,
                                                le_lane_cache_info* out,
                                                int32_t capacity);

/* Sets the wet-cache memory budget in BYTES (stereo entries at 2x frames,
 * toggled pairs, and in-flight enqueue copies all count against it). 0
 * disables caching and frees every entry (every lane plays live); negative is
 * clamped to 0. Direct store + an immediate eviction pass on the control
 * thread — no ring command (no heap pointer crosses to the audio thread
 * here; entries publish through their own atomic seam). The default is
 * appliance-tuned (LE_CACHE_DEFAULT_CAP_BYTES, 64 MiB). */
/* ---- the All tracks recorded-mix chain (slice 3e) ----
 *
 * The accepted design's third FX destination, beside the live inputs and the
 * per-track chains: "the single shared chain applied after the loop tracks are
 * combined". It is NOT the output bus — an output chain processes every source
 * routed to it (live monitoring, the click, backing), where this one processes
 * the recorded tracks alone, and runs before those other sources join.
 *
 * Its entries are always Post: the stage has no dry original of its own,
 * because it processes a sum computed live from lanes that each own their own
 * recording. There is no Pre count here.
 *
 * ONE config, N instances. Since slice 3b every source picks its own output
 * destinations, so the combined recorded mix is a per-destination quantity —
 * a track on Main and a track on Monitor are two different mixes. The chain
 * runs once per output bus, over the recorded contribution to that bus, on
 * that bus's own filter memory. Setting a type prepares every bus of the
 * configured device; le_engine_configure re-prepares them.
 *
 * An EMPTY chain (the default) leaves the per-track routing path bit-identical
 * to the pre-slice-3e engine — topology keys off emptiness, exactly like the
 * track bus. */
LE_EXPORT int32_t le_engine_set_all_tracks_fx(le_engine* engine, int32_t index,
                                              int32_t type);
LE_EXPORT int32_t le_engine_set_all_tracks_fx_count(le_engine* engine,
                                                    int32_t count);
LE_EXPORT int32_t le_engine_set_all_tracks_fx_param(le_engine* engine,
                                                    int32_t index,
                                                    int32_t param, float value);
LE_EXPORT int32_t le_engine_set_all_tracks_fx_enabled(le_engine* engine,
                                                      int32_t index,
                                                      int32_t enabled);
LE_EXPORT int32_t le_engine_set_all_tracks_fx_chain_enabled(le_engine* engine,
                                                            int32_t enabled);

/* ---- per-entry channel handling and level (slice 3e) ----
 *
 * The accepted design puts an input choice, an output choice and a level
 * around each instance in a chain: the input choice before its effects, the
 * output choice and then the level after them.
 *
 *   in_mode   0 Stereo (default, left and right as they arrive)
 *             1 Left only   — the incoming left on both sides
 *             2 Right only  — the incoming right on both sides
 *             3 Mono sum    — their average on both sides
 *   out_mode  0 Stereo (default) — keeps what the effects made; [placement]
 *                                  is a BALANCE over the two sides
 *             1 Mono            — averages them; [placement] is a PAN
 *   placement -1..1, centre 0 (default). One unity-centre law, the same the
 *             lanes, monitors and output buses use, so centre is exactly
 *             unity and a hard side is exactly silent.
 *   level     0..LE_FX_LEVEL_MAX, unity 1 (default). Applied last.
 *
 * Set as one call, because the four values are one control surface and a
 * half-applied change would be audible. Direct atomic publishes: they change
 * gain within an entry, never its DSP state, so nothing resets and there is
 * no ring command to order against. An entry left at its defaults is
 * bit-identical to one with no channel handling at all.
 *
 * A BYPASSED entry passes the signal through exactly as it arrived — the
 * choices belong to the entry, so they leave with it. */
LE_EXPORT int32_t le_engine_set_lane_fx_channels(le_engine* engine,
                                                 int32_t channel, int32_t lane,
                                                 int32_t index,
                                                 int32_t in_mode,
                                                 int32_t out_mode,
                                                 float placement, float level);
LE_EXPORT int32_t le_engine_set_monitor_input_fx_channels(
    le_engine* engine, int32_t input, int32_t index, int32_t in_mode,
    int32_t out_mode, float placement, float level);
LE_EXPORT int32_t le_engine_set_track_fx_channels(le_engine* engine,
                                                  int32_t channel,
                                                  int32_t index,
                                                  int32_t in_mode,
                                                  int32_t out_mode,
                                                  float placement, float level);
LE_EXPORT int32_t le_engine_set_output_fx_channels(le_engine* engine,
                                                   int32_t bus, int32_t index,
                                                   int32_t in_mode,
                                                   int32_t out_mode,
                                                   float placement,
                                                   float level);
LE_EXPORT int32_t le_engine_set_all_tracks_fx_channels(
    le_engine* engine, int32_t index, int32_t in_mode, int32_t out_mode,
    float placement, float level);

LE_EXPORT int32_t le_engine_set_fx_cache_cap(le_engine* engine, int64_t bytes);

/* Current wet-cache memory accounting in bytes (entries + in-flight copies).
 * Log/test-only telemetry. */
LE_EXPORT int64_t le_engine_fx_cache_used_bytes(le_engine* engine);

/* Track [channel]'s current content revision (a_audio_rev [R1]) — exposed so
 * the bump-site audit tests can assert every content mutation bumps. Returns
 * 0 for an out-of-range channel. */
LE_EXPORT uint32_t le_engine_track_audio_rev(le_engine* engine,
                                             int32_t channel);

/* ---- structural output gate ---- *
 * Turns hardware output [output] on/off as a routing target. A disabled output is
 * skipped in the mix fan-out regardless of any lane/monitor mask pointing at it,
 * while the stored masks are left untouched (re-enabling restores them). This is
 * distinct from a level mute: it changes the routing graph, not a gain. RT-safe
 * (applies mid-record without artifacts). A gate state for an output beyond the
 * device's channel count is stored but never affects audio. All outputs are
 * enabled by default and on every fresh configure. */
LE_EXPORT int32_t le_engine_set_output_enabled(le_engine* engine, int32_t output,
                                               int32_t enabled);

/* ---- performance recording (RT capture taps + capture-to-disk; parts 1-2 of
 * the DAW-export stack) ---- *
 * While armed, the audio thread copies two kinds of streams into pre-published
 * lock-free rings: the master capture (the first enabled output pair, tapped
 * BEFORE the master gain and limiter; mono when only one channel of it is
 * enabled), each hardware input actively monitored AT ARM as heard (stereo,
 * post-monitor-FX, volume and pan, silent while its monitor is off or
 * muted), and every input the device has (loopback channels aside) and every
 * instrument with a patch raw (#1805: mono, the clean sample before any of
 * that, every frame, whatever the monitor). Both sets are frozen at arm: an
 * input enabled or added later is not retroactively captured. Rings are
 * allocated control-side at arm and
 * published to the audio thread with LE_CMD_PERF_ARM; on overflow the audio
 * thread drops the frame and increments the overrun atomic — it never blocks
 * or allocates. Status (armed / frames / overruns) is exposed only via
 * le_snapshot; there is no separate query call.
 *
 * A dedicated background drain thread (perf_drain.h; spawned by le_perf_arm,
 * joined by le_perf_disarm) writes each stream as ORDERED 32-bit float WAV
 * PARTS (#1198): `master-001.wav`, `master-002.wav`, …,
 * `input-<n>-001.wav` and `input-raw-<n>-001.wav`, each at most `part_bytes`
 * long, header included. Every part starts with the same 84-byte header —
 * RIFF/WAVE, a 16-byte `fmt ` chunk (IEEE float, tag 3, 32 bits), a 32-byte
 * `sgno` chunk (the take id, the stream: 0 master, 1 + n input n as heard,
 * LE_PERF_RAW_STREAM_BASE + n input n raw, and the part index from 1), then
 * `data` — written with zero sizes and patched when the part is SEALED (full,
 * or at the end of the take), at which point its SHA-256 over the payload is
 * recorded. Samples are written as captured, never clamped; samples whose
 * magnitude exceeds 1.0 are counted per part (`overs`). A `performance.json`
 * sidecar listing the parts is rewritten every ~250 ms in `live_sidecar_dir`.
 * Finalize therefore copies nothing: the parts are the take.
 *
 * Every stream ends at the same frame, and a take stops on its own in three
 * cases (le_snapshot.perf_stop_reason, the sidecar's `stopped_early`):
 *   - the destination reaches its reserve: the drain re-reads the volume's
 *     free bytes every ~5 s and, between readings, subtracts every byte it
 *     writes; it writes the whole frames every stream can still take
 *     together above `reserve_bytes` plus LE_PERF_ALLOWANCE_BYTES, then stops
 *     (`reserve_reached`). A volume whose free space cannot be read has no
 *     budget and stops only on a failed write;
 *   - the storage falls behind: the first frame the audio thread could not
 *     queue ends the take there, with no padding and nothing after it
 *     (`slow_storage`). Frames counted but never tapped (#710) are not a
 *     storage fault: they are still filled with silence and the take goes on;
 *   - a write fails (`disk_full`, kept for every bundle already on disk).
 *
 * DURABILITY (#727, #1198 D4). A checkpoint thread, started and stopped with
 * the take, makes the take durable every `checkpoint_ms` without ever making
 * the drain wait on the device: it copies the progress the drain has
 * flushed, fdatasyncs every part, events.log and layer file that progress
 * names, syncs the take directory, then rewrites one of two fixed slot
 * files, `checkpoint-a.json` and `checkpoint-b.json`, alternately, in place
 * (truncate, write, fsync; never a rename, which FAT and exFAT do not make
 * atomic). Each slot names the take, the boot it was written in, its parts
 * with their frames, and ends with `"checksum"`: the SHA-256 hex of every
 * byte before that key. With `mirror_dir` the same bytes go to the same slot
 * there too. A final checkpoint is written when the take stops, on every
 * path. After a power cut at most the last `checkpoint_ms` is lost. */

/* Where and how one take is written (#1198). */
typedef struct le_perf_target {
  /* The take's directory on its destination (created if missing). */
  const char* capture_dir;
  /* Where performance.json is rewritten every drain cycle: the capture
   * directory for an Internal take, an Internal mirror directory for a take
   * on a removable volume (whose filesystem must not be touched every cycle).
   * NULL means capture_dir. */
  const char* live_sidecar_dir;
  /* The take's identity, written into every part's `sgno` chunk and the
   * sidecar. */
  uint8_t take_id[16];
  /* The removable volume generation the take is armed on, or -1 for Internal;
   * recorded in the sidecar so recovery can tell whether the volume stayed
   * mounted for the whole take. */
  int64_t volume_generation;
  /* The most one part file may hold, header included; 0 means
   * LE_PERF_PART_BYTES. Must leave room for at least one stereo frame and fit
   * the 32-bit RIFF size field. */
  uint64_t part_bytes;
  /* Seconds of audio each capture ring holds, 1 to LE_PERF_RING_SECONDS_MAX;
   * 0 means LE_PERF_RING_SECONDS_DEFAULT. Lowered (never below the default,
   * nor below the request) so that every ring together stays within
   * LE_PERF_RING_BYTES_MAX. At the floor the cap gives way: 32 inputs and 8
   * instruments, all monitored, at 96 kHz take 41 stereo rings of 2^19
   * samples and 40 raw mono rings of 2^18, 122 MiB. The sidecar's
   * `ring_seconds` and le_snapshot.perf_ring_seconds report what was
   * granted. */
  int32_t ring_seconds;
  /* Bytes the take must leave free on its destination, on top of
   * LE_PERF_ALLOWANCE_BYTES: Internal keeps its storage reserve, a removable
   * volume a small floor. UINT64_MAX means no budget: the take stops only on
   * a failed write. */
  uint64_t reserve_bytes;
  /* An Internal directory that receives a copy of every checkpoint, for a
   * take on a removable volume (the mirror wins over the stick's own slots);
   * NULL or empty for none. Created if missing. */
  const char* mirror_dir;
  /* How often the checkpoint thread makes the take durable, in ms (5000 for
   * a real take); 0 checkpoints only when the take stops. */
  int32_t checkpoint_ms;
  /* The take stops on its own (LE_PERF_STOP_IDLE, #1767) once this many
   * seconds have passed with nothing happening: no logged event a player's
   * action leaves, and no captured input sample above LE_PERF_ACTIVITY_DBFS
   * through the sound trigger's 100 Hz high-pass, so hum does not count.
   * Everything recorded is kept. 0 never stops it. */
  int32_t idle_stop_seconds;
  /* The longest the take runs before it stops on its own
   * (LE_PERF_STOP_LENGTH_LIMIT), in seconds, and then never past the frames
   * the rendered master stem can hold in one file on FAT32. 0 sets no limit. */
  int32_t max_seconds;
} le_perf_target;

/* 2,000,000,000 bytes: under FAT32's 4 GiB file limit, RIFF's 32-bit size
 * fields, and 2^31 for readers that keep RIFF sizes in a signed int. */
#define LE_PERF_PART_BYTES 2000000000ULL
#define LE_PERF_PART_HEADER_BYTES 84
/* The stream number of input n's raw recording (#1805) is this plus n; as
 * heard, input n is stream 1 + n. A file-format constant, independent of
 * LE_MAX_MONITORED_INPUTS so a capture keeps its meaning if that grows. */
#define LE_PERF_RAW_STREAM_BASE 100
#define LE_PERF_RING_SECONDS_DEFAULT 2
#define LE_PERF_RING_SECONDS_MAX 8
#define LE_PERF_RING_BYTES_MAX (64u * 1024u * 1024u)
/* Room kept above `reserve_bytes` for the files rewritten in place while a
 * take runs (the sidecar), which the budget does not count write by write. */
#define LE_PERF_ALLOWANCE_BYTES 1048576
/* The captured input level that counts as playing for idle_stop_seconds
 * (#1767), in dBFS after the sound trigger's 100 Hz high-pass: 6 dB under
 * the trigger's own threshold, and above the floor of a console left with
 * nobody playing (a peak of -46 dBFS over 18 idle minutes, #1747). */
#define LE_PERF_ACTIVITY_DBFS (-40.0)

/* Why the most recent take stopped (le_snapshot.perf_stop_reason). NONE while
 * a take runs; the first reason to happen is kept until the next arm. */
typedef enum le_perf_stop_reason {
  LE_PERF_STOP_NONE = 0,
  LE_PERF_STOP_DISARM = 1,          /* le_perf_disarm */
  LE_PERF_STOP_DEVICE_CHANGED = 2,  /* the engine reconfigured while armed */
  LE_PERF_STOP_WRITE_FAILED = 3,    /* a write failed; sidecar `disk_full` */
  LE_PERF_STOP_RESERVE_REACHED = 4, /* the destination reached its reserve */
  LE_PERF_STOP_SLOW_STORAGE = 5,    /* a capture ring overflowed */
  LE_PERF_STOP_IDLE = 6,            /* nothing happened for idle_stop_seconds */
  LE_PERF_STOP_LENGTH_LIMIT = 7,    /* the take reached its longest length */
} le_perf_stop_reason;

/* Arms performance-recording capture: allocates the master + per-monitor
 * rings, freezes the captured input set from whichever inputs are currently
 * monitored, publishes them to the audio thread, and starts the drain thread
 * writing `target` (copied; its strings need not outlive the call).
 * Idempotent (a second call while already armed is a no-op success — the
 * armed session keeps its original target; the repeat call's target must
 * still be valid but is otherwise unused). Returns LE_OK, LE_ERR_NOT_RUNNING
 * (not configured), LE_ERR_INVALID (null target, null/empty `capture_dir`, a
 * `part_bytes` with no room for a frame or past the RIFF limit, a
 * `ring_seconds` outside 0 to LE_PERF_RING_SECONDS_MAX, a negative
 * `checkpoint_ms`, no output enabled to capture, or ring allocation failure),
 * or LE_ERR_DEVICE (the drain thread could not be started — e.g. a directory
 * could not be created — or a previous disarm's quiescent wait bailed out and
 * left a stale drain session still live), or LE_ERR_NOT_READY (the take before
 * it is still being saved). */
LE_EXPORT int32_t le_perf_arm(le_engine* engine, const le_perf_target* target);

/* Says that the bundle has track `channel`'s loop as it was at content revision
 * `rev` (le_engine_track_audio_rev, read before the loop was). Said right before
 * le_perf_arm or le_perf_disarm for each loop written with its snapshot: any
 * other loop, and one that changed since, has its image staged by the capture
 * itself. LE_ERR_INVALID for an out-of-range channel. Control thread. */
LE_EXPORT int32_t le_perf_note_loop(le_engine* engine, int32_t channel,
                                    uint32_t rev);

/* Disarms performance-recording capture: tells the audio thread to stop
 * writing, waits for a published-quiescent handshake to confirm it has (so
 * there is never a use-after-free or an audio-thread free) — mirroring the
 * plugin-slot teardown handshake — then has the drain thread run one final
 * drain-and-flush pass. It returns once the take's audio is complete. The loop
 * images that are not written yet follow, with the last sidecar and checkpoint:
 * le_snapshot.perf_saving says when the take is whole. A device change and
 * le_engine_destroy wait for it. Idempotent (a second call while already disarmed is a no-op success).
 * Returns LE_OK, or LE_ERR_DEVICE if the callback did not come to it in time (a
 * stalled device). Then nothing has stopped: the callback will not apply it
 * later, the take goes on, and the next call is a Stop of its own, with loops
 * exported anew. */
LE_EXPORT int32_t le_perf_disarm(le_engine* engine);

/* Total and available bytes of the volume holding `path`, into
 * `*out_total_bytes` and `*out_free_bytes`. Returns LE_OK, LE_ERR_INVALID
 * (null/empty `path` or a null output), or LE_ERR_DEVICE if the platform
 * refused to answer (a path that does not exist, a filesystem that cannot
 * report). Both outputs are zeroed on failure so a stale read cannot leak.
 * Engine-free: it is a question about a directory, not about a running
 * capture, so it is also the check made BEFORE arming one, and the figure the
 * Storage page draws for Internal and for each removable volume (#1177).
 *
 * It is here rather than in the caller because the caller is Dart, which has no
 * free-space API at all — and the shell-out that filled that gap turned out to
 * be the most expensive thing on the appliance's real-time path. `Process.run`
 * is fork() + exec(), fork() holds mmap_lock for write for milliseconds while it
 * copies a 1.7 GB address space's page tables, and under PREEMPT_RT the audio
 * thread's next page fault sleeps behind it. A capture re-checked its volume
 * every 4.75 s, so a take forked the whole app twelve times a minute; every
 * audible dropout measured on the Pi 5 bench landed within 3 ms of one (#806).
 *
 * Answering it in C also keeps the struct layout in C. `statvfs` is shaped
 * differently on glibc and on macOS, and a Dart-side layout guess would not
 * fail loudly — it would report a plausible wrong number and stop a take that
 * had room.
 *
 * ALL THREE PLATFORMS ANSWER, which is a deliberate widening: the `df` this
 * replaced returned "cannot answer" on Windows, so the free-space floor (#640)
 * has never applied there. It does now. That is the behaviour the floor was
 * written for, but it is a change on a platform the click work did not
 * otherwise touch, so it is stated here rather than left to be discovered. */
LE_EXPORT int32_t le_volume_space(const char* path, uint64_t* out_total_bytes,
                                  uint64_t* out_free_bytes);

/* ---- recorded-audio identity and durable publication (#1198) ----
 * Engine-free, like le_volume_space: questions about bytes and paths, safe to
 * call from any thread and from a Dart background isolate with no engine.
 *
 * Recorded audio is identified by the SHA-256 of its sample payload, so an
 * intact copy is recognised wherever it is and whatever it is called, and a
 * damaged or different file never passes for it (accepted behaviour 6.10:
 * "same name is not enough"). `out` receives the 32-byte digest. */

/* SHA-256 of `length` bytes at `data` (`data` may be NULL only when `length`
 * is 0). Returns LE_OK, or LE_ERR_INVALID for a NULL `out`, a NULL `data`
 * with a non-zero length, or a length this platform cannot address. */
LE_EXPORT int32_t le_digest_bytes(const void* data, uint64_t length,
                                  uint8_t* out);

/* SHA-256 of `length` bytes of the regular file at `path` (UTF-8) starting at
 * byte `offset`; `length` = UINT64_MAX means through the end of the file.
 * Reads in 64 KiB chunks, so a multi-gigabyte recording costs no memory.
 * Returns LE_OK; LE_ERR_INVALID for a NULL or empty `path` or NULL `out`;
 * LE_ERR_NOT_FOUND when nothing exists at `path`; LE_ERR_TRUNCATED when the
 * file is shorter than `offset` + `length` (a damaged file never yields a
 * digest of what happens to be left); LE_ERR_DEVICE when it cannot be opened
 * for another reason, is not a regular file, or a read fails. The codes tell
 * a missing recording from a damaged one without a separate stat that the
 * file could change under. */
LE_EXPORT int32_t le_digest_file(const char* path, uint64_t offset,
                                 uint64_t length, uint8_t* out);

/* Incremental SHA-256 over memory the caller feeds in pieces, so a large
 * buffer in another language's heap is hashed through a small native window
 * instead of being copied whole. `state` is caller-owned, at least
 * LE_DIGEST_STATE_BYTES long and 8-byte aligned; begin initialises it,
 * update adds `length` bytes, end writes the 32-byte digest to `out` (the
 * state must be begun again before reuse). Each returns LE_OK, or
 * LE_ERR_INVALID for a NULL state or out, a `state_bytes` below
 * LE_DIGEST_STATE_BYTES, NULL `data` with a non-zero length, or a length this
 * platform cannot address. */
/* Keep this a plain number: ffigen only exports a macro that is a literal,
 * and the Dart side sizes its state buffer from the generated constant. */
#define LE_DIGEST_STATE_BYTES 128
LE_EXPORT int32_t le_digest_begin(void* state, uint64_t state_bytes);
LE_EXPORT int32_t le_digest_update(void* state, const void* data,
                                   uint64_t length);
LE_EXPORT int32_t le_digest_end(void* state, uint8_t* out);

/* Makes the directory entries of `path` durable: open + fsync on POSIX, which
 * is what makes a rename into that directory survive a power cut (fsync on
 * the renamed file does not cover its name; on vfat the renamed file needs
 * le_fs_sync_file_errno as well). Dart cannot open a directory, so the atomic
 * publication of a bundle (tmp, fsync, rename, then this) needs it here. On Windows there is no directory handle to flush; it reports only
 * whether the directory exists. Returns LE_OK; LE_ERR_INVALID for a NULL or
 * empty `path`; LE_ERR_DEVICE when the directory cannot be opened or the sync
 * fails. */
LE_EXPORT int32_t le_fs_sync_dir(const char* path);

/* le_fs_sync_dir, also reporting why it failed: on LE_ERR_DEVICE,
 * *out_errno (when not NULL) is the OS error (ENOENT for a missing path,
 * ENOTDIR for a file, EIO from a drive that went away mid-sync), so a caller
 * can tell a pulled drive from a failing one (#1177). *out_errno is 0 on
 * LE_OK. */
LE_EXPORT int32_t le_fs_sync_dir_errno(const char* path, int32_t* out_errno);

/* Makes the file at `path` durable: open + fsync on POSIX, FlushFileBuffers on
 * Windows. What a rename on vfat needs besides le_fs_sync_dir: the rename
 * writes the new entry with size 0 and first cluster 0, and only the file's
 * inode, which this writes, fills them in (#1801). Returns LE_OK;
 * LE_ERR_INVALID for a NULL or empty `path`; LE_ERR_DEVICE when the file
 * cannot be opened or the sync fails, with *out_errno (when not NULL) the OS
 * error, 0 on LE_OK. */
LE_EXPORT int32_t le_fs_sync_file_errno(const char* path, int32_t* out_errno);

/* On Linux, makes everything written to the volume that holds `path`
 * durable and flushes the device's cache: syncfs(2), then fsync of `path`.
 * A directory sync is not enough on vfat, where a rename writes the new
 * entry with size 0 and the file's inode fills it in only when written back
 * (#1797). Elsewhere it is narrower: F_FULLFSYNC of `path` on macOS, fsync
 * of `path` on other POSIX systems, and on Windows as le_fs_sync_dir.
 * `path` must be a directory on that volume. Returns LE_OK; LE_ERR_INVALID
 * for a NULL or empty `path`; LE_ERR_DEVICE when it cannot be opened or the
 * sync fails, with *out_errno (when not NULL) the OS error, 0 on LE_OK. */
LE_EXPORT int32_t le_fs_sync_volume_errno(const char* path,
                                          int32_t* out_errno);

/* Renames `from` to `to` (both UTF-8) only if nothing is at `to`, as one
 * atomic step: renameat2(RENAME_NOREPLACE) on Linux, renamex_np(RENAME_EXCL)
 * on macOS, MoveFileExW without MOVEFILE_REPLACE_EXISTING on Windows. A copy
 * publishes its part this way, so a name another writer took meanwhile is
 * never overwritten and no empty placeholder ever stands at the final name
 * (#1177, #1195).
 *
 * Returns LE_OK with *out_errno = 0; LE_ERR_INVALID for a NULL or empty path
 * or a NULL `out_errno`; LE_ERR_UNSUPPORTED when this kernel or filesystem
 * cannot refuse a replacement (the caller then falls back); LE_ERR_DEVICE
 * with *out_errno set to the OS error otherwise, EEXIST when `to` is taken. */
LE_EXPORT int32_t le_fs_rename_noreplace(const char* from, const char* to,
                                         int32_t* out_errno);

/* Gives the file at `from` the second name `to` (a hard link, both UTF-8): one
 * file under two names, which stays while either is left. A session save
 * takes over the unchanged recordings of the save before it this way, without
 * writing them again (SEG-58). `to` must be free and on the same volume; make
 * it durable with le_fs_sync_dir on its directory.
 *
 * Returns LE_OK with *out_errno = 0; LE_ERR_INVALID for a NULL or empty path
 * or a NULL `out_errno`; LE_ERR_DEVICE with *out_errno set to the OS error
 * otherwise: EEXIST when `to` is taken, EPERM or ENOTSUP when the filesystem
 * has no hard links. */
LE_EXPORT int32_t le_fs_link(const char* from, const char* to,
                             int32_t* out_errno);

/* Repairs a float WAV part the engine's writer opened but never sealed (a
 * power cut or a crash), or cuts one back to a trusted length, for the
 * recording recovery (#1198) and anything else that salvages a part: keeps
 * the first min(whole frames present, `max_frames`) frames, truncates
 * anything after them (a torn last frame included), patches the RIFF and data
 * sizes and fsyncs. UINT64_MAX keeps every whole frame. `*kept` (may be NULL)
 * receives the frames kept. The file must be 32-bit float in the writer's
 * layout (RIFF/WAVE, `fmt `, an optional caller chunk such as `sgno`, then
 * `data`, whose size may still be the open file's zero). Returns 1 on
 * success, 0 when the file is not in that layout or a read or write fails.
 * The one size patcher; implemented by the native WAV writer (engine_wav.c). */
LE_EXPORT int32_t le_wav_patch_sizes(const char* path, uint64_t max_frames,
                                     uint64_t* kept);

/* ---- offline performance renderer (parts 7-8 of the DAW-export stack) ----
 * Reconstructs, from a FINALIZED capture directory (part 6's
 * `performance.json` + `events.log` + `loops/` + retired-layer PCM), on a
 * dedicated worker thread: full-length per-lane dry stems (part 7,
 * `stems/dry/track<channel>-lane<lane>.wav`, #1824), per-lane wet
 * (FX-applied) stems and a reconstructed master bus (part 8,
 * `stems/wet/track<channel>-lane<lane>.wav` + `stems/wet/master.wav`: the
 * lanes' sum + the captured output's stages — this feature's golden-parity
 * guardrail against the live-captured master; none for a take armed
 * before capture destinations, #1855), listed in `stems/stems.json`.
 * Reads exclusively from disk — no live-engine dependency — so a render can
 * run concurrently with live looping, and a crash-salvage render is free. */

/* Starts an offline render of the finalized capture at `capture_dir`: spawns
 * a worker thread that writes `stems/dry/track<channel>-lane<lane>.wav` +
 * `stems/wet/track<channel>-lane<lane>.wav` under `capture_dir` for every
 * lane of every non-empty track (#1824), `stems/heard/track<channel>.wav`,
 * stereo, for every track with effects of its own (SEG-362),
 * `stems/wet/master.wav` (none for a take armed before capture
 * destinations, #1855) and the index
 * `stems/stems.json`, all a block at a time together (#1747),
 * each published at its path once it seals, with poll-based progress.
 * Returns LE_OK once the worker thread is launched (this call never blocks
 * on the render itself), LE_ERR_INVALID
 * for a null engine/capture_dir or an empty capture_dir, or
 * LE_ERR_ALREADY_RUNNING if a render is already active on this engine. */
LE_EXPORT int32_t le_perf_render_begin(le_engine* engine,
                                       const char* capture_dir);

/* Reads the current render's progress: `*done` (0 while rendering, 1 once
 * finished), `*progress_pct` (0..100, monotonic), `*track_count` (how many
 * entries `le_perf_render_track_status` can currently read: every track's,
 * once the stems are written, before `*done`).
 * Safe to call whether or not a render is active — with none active,
 * `*done` reads 1, `*progress_pct` reads 100, `*track_count` reads 0. Any
 * output pointer may be NULL to skip that field. Returns LE_OK while
 * rendering, with none active, or after a finished render; after a render
 * that could not read a complete, valid manifest it returns that terminal
 * failure (LE_ERR_INVALID for unusable data, LE_ERR_DEVICE when the worker
 * could not allocate) with `*done` 1 and no invented track results. Returns
 * LE_ERR_INVALID for a null engine. */
LE_EXPORT int32_t le_perf_render_poll(le_engine* engine, int32_t* done,
                                     int32_t* progress_pct,
                                     int32_t* track_count);

/* Reads render result `index`'s (0..track_count-1, from the most recent
 * le_perf_render_poll) track channel and outcome (`*succeeded`: 1 if its
 * stem was written, 0 on a per-stem failure — the umbrella's "partial
 * success" posture: one failed stem does not abort the others). `*succeeded`
 * reflects BOTH the dry and wet stem for that channel — either one failing
 * marks the track failed, since a wet stem with no matching dry source is
 * not a usable partial result. Returns LE_OK, or LE_ERR_INVALID for a null
 * engine / out-of-range index. */
LE_EXPORT int32_t le_perf_render_track_status(le_engine* engine,
                                              int32_t index, int32_t* channel,
                                              int32_t* succeeded);

/* Cancels an in-progress render and joins the worker thread; a no-op when no
 * render is active. Cancellation is checked once per block of the render
 * (#1747), so this returns once the worker has stopped, a block later at
 * most, and removes the stems it had begun: no partial stem file stays.
 * Returns LE_OK, or LE_ERR_INVALID for a null engine. */
LE_EXPORT int32_t le_perf_render_cancel(le_engine* engine);

/* ---- a track or an input of a take with other pedals (SEG-349) ----
 * Renders one looper track of a finished take again, as it was heard but
 * through the pedals of a spec: what stems/heard/track<c>.wav is, sample for
 * sample when the spec holds the pedals of the take. Or one captured input:
 * what input-<n>-NNN.wav is, from its raw recording. */

/* Begins writing the track or the input to `out`, a stereo float WAV as long
 * as the take, on a worker thread that reads only the files in `capture_dir`.
 * `spec` is JSON, without exponents in its numbers:
 *
 *   {"channel": 0,
 *    "unmuted": false,
 *    "centred": false,
 *    "lanes": [{"lane": 0, "clean": false, "chainEnabled": true,
 *               "effects": [...]}],
 *    "track": {"chainEnabled": true, "effects": [...]},
 *    "moves": [[frame, lane, slot, param, value], ...]}
 *
 * `effects` are entries of performance.json's own shape. The chains stand from
 * the start of the take; a lane that is not listed has none. `moves` are the
 * switches and settings that change after that, in order: lane -1 is the
 * track's own chain, param -1 the switch of the slot, and slot -1 with it the
 * switch of the chain. All that the take logged of the track's pedals is left
 * out, and everything else of it stays. `unmuted` leaves out the mutes of its
 * lanes and other tracks' solo too, and `centred` the pans of its lanes: what
 * was all at one side has nothing on the other. `clean` plays a lane from its
 * clean recording where the take has the sound of its pedals recorded as well.
 * Settings are 0..1. A spec with a value or a type that no pedal can have is
 * refused whole.
 *
 * An input has one chain and no lanes, and -1 in `moves` is that chain:
 *
 *   {"input": 0, "centred": false, "chainEnabled": true, "effects": [...],
 *    "moves": [[frame, -1, slot, param, value], ...]}
 *
 * Its level, its mutes and when it was heard stay as the take logged them. Its
 * pedals start at rest: what rang on from before the take is in no recording.
 * Refused for a take with an events.log older than version 31, for one that
 * lost log entries, for an input whose raw recording is not there, and for an
 * instrument, whose raw recording is one channel of the two it was heard in.
 *
 * A file that is at `out` is removed first. Until the new one is whole it is
 * `out`.part. A reader may read there the frames
 * that le_perf_remake_poll tells, behind a header of 44 bytes without sizes.
 *
 * Returns LE_OK once the thread runs, LE_ERR_INVALID for a bad argument, and
 * LE_ERR_ALREADY_RUNNING until the last remake, cancelled or not, is done. */
LE_EXPORT int32_t le_perf_remake_begin(le_engine* engine,
                                       const char* capture_dir,
                                       const char* spec, const char* out);

/* `*done` (may be NULL) is 0 while the worker runs and 1 when it has stopped
 * or never ran; `*frames` (may be NULL) is how many frames can be read. Once
 * done, returns how the last remake ended: LE_OK when the file is in place,
 * LE_ERR_NOT_READY when it was cancelled, LE_ERR_INVALID when the take or the
 * spec could not be read, a lane of it could not be set up or the take is too
 * long for one file, LE_ERR_DEVICE when memory or the disk ran short. Nothing
 * is left unless it is LE_OK, and `*frames` is 0 then. */
LE_EXPORT int32_t le_perf_remake_poll(le_engine* engine, int32_t* done,
                                      uint64_t* frames);

/* Asks the worker to stop and returns at once; it stops within a block, or
 * after the file it is loading. A no-op when it does not run. */
LE_EXPORT int32_t le_perf_remake_cancel(le_engine* engine);

/* ---- the listening copy of a recording (SEG-350) ----
 * The main recording is kept as it was played: quieter than released music,
 * with peaks over full scale. The listening copy is what is heard and passed
 * on: the same frames at -12 LUFS (ITU-R BS.1770, gated) with no true peak
 * over -1 dBTP, as 24-bit WAV. One gain for the whole recording, then a
 * lookahead limiter. The gain is at most 20 dB; a recording with nothing to
 * measure keeps its level. */

/* The folder of a recording that holds the copies, one for each part of the
 * main recording and with the same name. */
#define LE_PERF_LISTENING_DIR "listening"

/* Writes the listening copies of `files` (`count` names in `dir`, the parts of
 * one main recording in order) into `dir`/listening, on a worker thread. They
 * are written into `dir`/listening.part, which takes its name when all are
 * complete and on the disk, so a listening folder is never half written. Any
 * listening folder must have been removed first, or the work fails.
 * Reads only those files and touches nothing of the running engine.
 * Returns LE_OK once the thread runs, LE_ERR_INVALID for a bad argument, and
 * LE_ERR_ALREADY_RUNNING until the last work, cancelled or not, is done. */
LE_EXPORT int32_t le_perf_loudness_begin(le_engine* engine, const char* dir,
                                         const char* const* files,
                                         int32_t count);

/* `*done` (may be NULL) is 0 while the worker runs and 1 when it has stopped
 * or never ran. Once done, returns how the last work ended: LE_OK when the
 * copy is in place, LE_ERR_NOT_READY when it was cancelled, LE_ERR_INVALID
 * when the recording could not be read, LE_ERR_DEVICE when the copy could not
 * be written. Whatever was written is removed unless it is LE_OK. */
LE_EXPORT int32_t le_perf_loudness_poll(le_engine* engine, int32_t* done);

/* Asks the worker to stop and returns at once; it stops within a block, or
 * after the sync it is in. A no-op when it does not run. */
LE_EXPORT int32_t le_perf_loudness_cancel(le_engine* engine);

/* ---- effect-chain fingerprints (control thread; FX divergence detection) ---- *
 * An order-sensitive 64-bit hash of a lane's / monitor's PUBLISHED effect chain:
 * for each of the a_fx_count active entries, its type, plus (for a built-in) its
 * float bits of the parameters its type reads (le_fx_param_count; none for an
 * unknown code) — a plugin entry contributes its type only
 * (its params live in the plugin host, not a_fx_param). The empty chain hashes
 * to the FNV-1a offset basis. This is DETECTION only, not a chain readback: the
 * Dart repository owns the chain and computes the identical hash over its cache,
 * so a debug assert / the sequence fuzzer can catch a cache-vs-engine divergence
 * without the engine ever narrating the chain back. Scanned on the control thread
 * off the published a_fx_* atomics (the race-free seam, like le_max_fx_latency);
 * the audio thread never reads it. Out-of-range args return 0. */
LE_EXPORT uint64_t le_engine_lane_fx_fingerprint(le_engine* engine,
                                                 int32_t channel, int32_t lane);
LE_EXPORT uint64_t le_engine_monitor_fx_fingerprint(le_engine* engine,
                                                    int32_t input);

/* ---- session persistence ---- *
 * Save: read each track's loop PCM with le_engine_export_track. Load: clear the
 * engine (so every track is EMPTY), le_engine_import_track each stem, then
 * le_engine_commit_session to establish the master with tracks stopped. Per-track
 * buffers are mono (one sample per frame). */

/* Copies up to `max_frames` frames of track `channel`'s mono loop into `out`;
 * returns the number of frames written (the track length, clamped to
 * `max_frames`), or 0 on a bad argument / empty track. Reads the live buffer —
 * call when the track is not capturing. */
LE_EXPORT int32_t le_engine_export_track(le_engine* engine, int32_t channel,
                                         float* out, int32_t max_frames);

/* Copies up to `max_frames` frames of track `channel`'s lane `lane` mono loop
 * into `out`; returns the number of frames written (the lane's length,
 * clamped to `max_frames`), 0 for a valid-but-empty lane, or LE_ERR_INVALID
 * for an out-of-range channel/lane or a non-positive `max_frames`. On a
 * successful (valid-argument) call this is byte-identical to
 * le_engine_export_track (which is equivalent to lane 0 and untouched by
 * this addition) — call when the track is not capturing. The two functions
 * intentionally diverge on invalid-argument return codes: this one
 * distinguishes LE_ERR_INVALID from 0 because it has a `lane` argument to
 * validate separately; le_engine_export_track has no such argument and
 * returns 0 uniformly for any bad input. */
LE_EXPORT int32_t le_engine_export_track_lane(le_engine* engine,
                                              int32_t channel, int32_t lane,
                                              float* out, int32_t max_frames);

/* Loads `frames` mono frames of PCM into track `channel`'s buffer and records
 * the length. The track must be EMPTY (LE_ERR_INVALID otherwise); the unfilled
 * tail is zeroed. The track becomes STOPPED on le_engine_commit_session. Returns
 * LE_OK or an le_result error. Equivalent to le_engine_import_track_lane with
 * lane == 0. */
LE_EXPORT int32_t le_engine_import_track(le_engine* engine, int32_t channel,
                                         const float* pcm, int32_t frames);

/* Loads `frames` mono frames of PCM into track `channel`'s lane `lane`, the
 * multi-lane restore counterpart of le_engine_export_track_lane. The track must
 * be EMPTY (LE_ERR_INVALID otherwise); the unfilled tail is zeroed. Importing a
 * lane >= the current active count grows lane_count to activate it for playback
 * (the new lane takes its standard record route, input == lane index). Lane 0 is
 * the primary import and resets the track's redo/empty accounting; additional
 * lanes only fill their own buffer (they share the track's one undo span). Call
 * lane 0 first, then each further lane, then le_engine_commit_session. Returns
 * LE_OK or an le_result error. */
LE_EXPORT int32_t le_engine_import_track_lane(le_engine* engine, int32_t channel,
                                              int32_t lane, const float* pcm,
                                              int32_t frames);

/* ---- overdub-layer (undo/redo) persistence ---- *
 * A track's full history is its list of entries (le_engine_export_history)
 * plus the ordered set of pool buffers per lane they name:
 * undo_stack[0..undo_count) (oldest first), then the live buffer, then the
 * redo stack read top-down. le_engine_export_layer reads the buffers by a
 * linear image `ordinal`, and le_engine_import_layer + le_engine_finalize_history
 * rebuild them with their kinds. The stacks are track-owned and shared across
 * lanes in lockstep, so every lane carries the same image count at the same
 * ordinals. */

/* Writes the content key of each of track `channel`'s images into `keys`, in
 * ordinal order (le_engine_export_layer), up to `max` of them, and returns how
 * many there are. A key names one content of the track for the engine's
 * lifetime: an image keeps it wherever Undo, Redo, Peel, a length edit or a
 * Clear puts it, and audio written later never has a key seen before. So a
 * key that is no longer listed names audio the track no longer holds
 * (SEG-138). Meaningful for a settled track only: a take being recorded has
 * no key of its own until it closes. Copies no audio. Control thread. */
LE_EXPORT int32_t le_engine_export_image_keys(le_engine* engine,
                                              int32_t channel, uint32_t* keys,
                                              int32_t max);

/* Keeps track `channel`'s image at `ordinal` (le_engine_export_layer) readable
 * while the player plays on, and returns the hold's id, or a negative error.
 * The image stays the one held whatever Undo, Clear, an overdub or a new take
 * do to the track. An Undo or Redo step can still be given up when memory runs
 * short; the image that was the loop when it was held never is. It is gone only
 * when a Clear ends an overdub over it before the overdub's layer was whole:
 * then nobody has it any more. An image held twice has one id, released twice.
 * Release every hold with le_engine_hold_release. For a settled track:
 * LE_ERR_NOT_READY when an overdub starts just now. Control thread. */
LE_EXPORT int32_t le_engine_hold_image(le_engine* engine, int32_t channel,
                                       int32_t ordinal);

/* Copies up to `frames` frames of lane `lane` of a held image, from frame
 * `offset`, into `out`: mono, or with `heard` the heard image as L, R pairs.
 * Returns the frames written; 0 past the end or when the lane has none. With
 * `frames` 0 nothing is copied and the image's length is returned.
 * `stamp` names the content read: a take's own ending (its seam fold, its
 * effects' tail) can still be added to a loop that has just closed, and then
 * the stamp changes and what was read before is to be read again.
 * LE_ERR_NOT_READY while an overdub moves the image: ask again later.
 * LE_ERR_NOT_FOUND once the image is gone. Control thread. */
LE_EXPORT int32_t le_engine_hold_read(le_engine* engine, int32_t hold,
                                      int32_t lane, int32_t heard,
                                      int32_t offset, int32_t frames,
                                      float* out, uint32_t* stamp);

/* Whether a held image is still what a session recorded at another rate brought
 * (le_engine_import_begin_own), with nothing recorded over it since: returns its
 * recorded frames, and its rate in `rate`, for le_engine_hold_read_recorded. 0
 * for any other image, which the device's rate says all about.
 * LE_ERR_NOT_READY and LE_ERR_NOT_FOUND as le_engine_hold_read. Control
 * thread. */
LE_EXPORT int32_t le_engine_hold_recorded(le_engine* engine, int32_t hold,
                                          int32_t* rate);

/* le_engine_hold_read of such an image as it was recorded, sample for sample:
 * `offset` and `frames` count recorded frames. LE_ERR_NOT_FOUND for any other
 * image. Control thread. */
LE_EXPORT int32_t le_engine_hold_read_recorded(
    le_engine* engine, int32_t hold, int32_t lane, int32_t heard,
    int32_t offset, int32_t frames, float* out, uint32_t* stamp);

/* Lets go of a hold. LE_ERR_INVALID for an id that is not held. */
LE_EXPORT int32_t le_engine_hold_release(le_engine* engine, int32_t hold);

/* Copies up to `max_frames` frames of track `channel`'s lane `lane` image at
 * `ordinal` into `out`. Ordinals run oldest→newest: `[0, undo_count)` are the
 * undo snapshots, `undo_count` is the live buffer, and the redo snapshots
 * follow, newest-adjacent first; a redo-side peel marker holds no image and
 * takes no ordinal (le_engine_export_history). Each image has its own length
 * (a length edit's images differ, #1168): `max_frames` 0 returns that length
 * without copying (`out` may then be NULL). Returns the frames written (the
 * image's length, clamped to `max_frames`), 0 for an empty layer, or
 * LE_ERR_INVALID for an out-of-range channel/lane/ordinal, a negative
 * `max_frames`, or a slot shorter than its image. Control thread; call when
 * the track is not capturing. */
LE_EXPORT int32_t le_engine_export_layer(le_engine* engine, int32_t channel,
                                         int32_t lane, int32_t ordinal,
                                         float* out, int32_t max_frames);

/* The heard image (#1713) of the same image: up to `max_frames` frames as
 * INTERLEAVED STEREO (left, right) into `out` (2 * max_frames floats).
 * Returns the frames written, 0 when the image has no heard image (or is
 * empty), and the image's length without copying for `max_frames` 0.
 * Otherwise as le_engine_export_layer. */
LE_EXPORT int32_t le_engine_export_layer_heard(le_engine* engine,
                                               int32_t channel, int32_t lane,
                                               int32_t ordinal, float* out,
                                               int32_t max_frames);

/* The live image's heard image (#1713) of track `channel`'s lane `lane`, as
 * le_engine_export_track_lane but interleaved stereo (2 * max_frames floats
 * at `out`). Returns the frames written, or 0 when the live take has no
 * heard image. */
LE_EXPORT int32_t le_engine_export_track_lane_heard(le_engine* engine,
                                                    int32_t channel,
                                                    int32_t lane, float* out,
                                                    int32_t max_frames);

/* Stages the image at `ordinal` (which becomes the pool slot index) of track
 * `channel`'s lane `lane`, `frames` frames long, into an EMPTY track, and takes
 * its memory. le_engine_import_write then hands it its audio, block by block, so
 * a recording goes from its file into the loop without a copy of it in memory.
 * With `heard` nonzero it begins the heard image (#1713) of the clean image
 * begun last on the lane, which must be whole and as long.
 *
 * Lane 0 comes first. One image of a lane at a time, each whole before the next,
 * from ordinal 0, where the lane starts over; then le_engine_finalize_history and le_engine_commit_session,
 * which refuse a track with an image that is not whole. A lane >= the active
 * count is activated. An import that is given up is ended by a Clear of the
 * track.
 * Returns LE_OK, LE_ERR_NOT_READY while a heard image of the track is in flight,
 * or LE_ERR_INVALID as le_engine_import_layer. Control thread. */
LE_EXPORT int32_t le_engine_import_begin(le_engine* engine, int32_t channel,
                                         int32_t lane, int32_t ordinal,
                                         int32_t heard, int32_t frames);

/* le_engine_import_begin for an image that was recorded at another rate: `frames`
 * frames at `rate` that stand for `len` frames of the device. It stays as it was
 * recorded and is converted as it plays (SEG-288), so it takes the memory it
 * took there, and a save gets it back unchanged (le_engine_hold_read_recorded).
 * le_engine_finalize_history is given `len` for it. Every lane of an image has
 * the same three, and lane 0's is whole before the next lane's begins.
 * LE_ERR_INVALID also for an image at the device's rate and length, and
 * LE_ERR_CAPACITY when the memory cannot be had. Control thread. */
LE_EXPORT int32_t le_engine_import_begin_own(le_engine* engine, int32_t channel,
                                             int32_t lane, int32_t ordinal,
                                             int32_t heard, int32_t frames,
                                             int32_t rate, int32_t len);

/* The next `frames` frames of the image le_engine_import_begin staged last on
 * the lane: mono, or interleaved stereo for its `heard` image. LE_ERR_INVALID
 * for another image, for more than it still waits for, or once the track was
 * cleared. Control thread. */
LE_EXPORT int32_t le_engine_import_write(le_engine* engine, int32_t channel,
                                         int32_t lane, int32_t ordinal,
                                         int32_t heard, const float* pcm,
                                         int32_t frames);

/* Gives back the memory of every loop, before a session is opened in its place:
 * the takes nothing can bring back and the buffers their steps left.
 * LE_ERR_INVALID while a track holds a take or can restore one (also until a
 * Clear has run), and LE_ERR_NOT_READY while the callback or a hold
 * (le_engine_hold_image) may still read a buffer: ask again in a moment. Control
 * thread. */
LE_EXPORT int32_t le_engine_release_loops(le_engine* engine);

/* The bytes a session opened now may take: what is free beside the reserve
 * (SEG-300), and what le_engine_release_loops would give back. INT64_MAX when
 * the free memory is not known, 0 for NULL. Gives back what no loop and no step
 * uses on the way.
 *
 * With `loops` it is what the loops alone may take, without their steps: half of
 * the reserve too. A take leaves all of it, so loops that were recorded on a
 * device still fit there when something else takes up to that much more than it
 * did then. Control thread. */
LE_EXPORT int64_t le_engine_session_room(le_engine* engine, int32_t loops);

/* The bytes one image of `frames` takes on one lane when it is imported, with
 * `heard` those of its heard image: at the device's rate with `rate` 0
 * (le_engine_import_begin), else as le_engine_import_begin_own has it. 0 for an
 * invalid length. */
LE_EXPORT int64_t le_engine_import_bytes(le_engine* engine, int32_t frames,
                                         int32_t rate, int32_t len,
                                         int32_t heard);

/* Loads `frames` mono frames into track `channel`'s lane `lane` at image
 * `ordinal` (which becomes the pool slot index), staging a reconstruction into
 * an EMPTY track. Call once per (lane, ordinal) — ordinals contiguous from 0 —
 * then le_engine_finalize_history, which publishes the live image's length
 * over the staged one, then le_engine_commit_session. Importing a lane >= the
 * active count activates it. Returns LE_OK, or LE_ERR_INVALID for a
 * non-EMPTY track, an `ordinal` past the pool cap, or an oversized `frames`. */
LE_EXPORT int32_t le_engine_import_layer(le_engine* engine, int32_t channel,
                                         int32_t lane, int32_t ordinal,
                                         const float* pcm, int32_t frames);

/* Gives the image le_engine_import_layer just staged at (`channel`, `lane`,
 * `ordinal`) its heard image (#1713): `frames` frames of INTERLEAVED STEREO
 * at `pcm`, exactly the clean image's length. Call right after that image's
 * le_engine_import_layer (before the lane's next one) and before
 * le_engine_finalize_history. Returns LE_OK, LE_ERR_NOT_READY while an
 * attach is in flight, or LE_ERR_INVALID when the lane's last staged clean
 * image is not this one at this length, or for any reason
 * le_engine_import_layer would refuse. */
LE_EXPORT int32_t le_engine_import_layer_heard(le_engine* engine,
                                               int32_t channel, int32_t lane,
                                               int32_t ordinal,
                                               const float* pcm,
                                               int32_t frames);

/* Publishes a track reconstructed by le_engine_import_layer with its history
 * (#1164, #1168): `count` entries in le_engine_export_history order
 * (`kinds[i]`, `skipped[i]`, `starts[i]`), the first `undo_count` of them on
 * the undo stack and the rest on the redo stack top-down, and the length of
 * each of its `images` images by ordinal (`lens`; the live image is ordinal
 * `undo_count`). Image-bearing entries take slot == image ordinal and a
 * redo-side peel entry becomes a marker without an image; every active lane
 * is republished in lockstep with the live length and the undo, redo and peel
 * depths. Strict: LE_ERR_INVALID for a non-EMPTY track, an unknown kind, a
 * `skipped` outside [0, LE_POOL_SLOTS) or nonzero on a kind other than peel,
 * a `starts` outside +-max_loop_frames or nonzero on a kind other than a
 * length edit, a clear restore point anywhere but the last entry on the redo
 * side, an undo-side peel whose `skipped` exceeds the run of peel entries
 * directly beneath it (unless that run reaches the bottom: pool eviction), a
 * redo-side peel marker that would find no layer to peel when Redo reaches
 * it, `images` not the history's image count or more than LE_POOL_SLOTS, an
 * image length outside (0, max_loop_frames] or other than its lineage gives
 * (an image is as long as the nearest length edit at or nearer live on its
 * stack names, else as long as the live image), or a torn reconstruction (an
 * image not staged at its length on every active lane). Returns LE_OK
 * otherwise. */
LE_EXPORT int32_t le_engine_finalize_history(
    le_engine* engine, int32_t channel, const int32_t* kinds,
    const int32_t* skipped, const int32_t* starts, int32_t count,
    int32_t undo_count, const int32_t* lens, int32_t images);

/* Lists track `channel`'s history entries in image-ordinal order (#1164):
 * the undo stack oldest first, then the redo stack top-down. `kinds[i]` is the
 * entry's kind (0 overdub layer, 1 clear restore point, 2 peel, 4 length
 * edit; 3 is unallocated), `skipped[i]` its peel payload and `starts[i]`
 * a length edit's playhead map (0 for every other kind). A redo-side peel
 * entry is a marker without an image: le_engine_export_layer's ordinals count
 * image-bearing entries only, so a track's image count is
 * `undo_count + 1 + (redo entries that are not peel markers)`. Writes at most
 * `max` entries, stores the undo stack's entry count in `*undo_count` (the
 * first `*undo_count` entries are the undo side and ordinal `*undo_count` is
 * the live image), and returns the track's TOTAL entry count (which may exceed
 * `max`), or LE_ERR_INVALID for a bad handle, channel, NULL pointer or
 * negative `max`. `*undo_count` is the raw stack count, not the snapshot's
 * undo_depth: that one reads 0 while a content-giving command (a clear
 * restore) is in flight, so a Session capture must split by this value.
 * Control thread. */
LE_EXPORT int32_t le_engine_export_history(le_engine* engine, int32_t channel,
                                           int32_t* kinds, int32_t* skipped,
                                           int32_t* starts, int32_t max,
                                           int32_t* undo_count);

/* Sets the span an imported take was laid down against (#1179 Part 4b):
 * the shared-clock length it played over at its own speed, as a Session
 * saved it from le_track_snapshot.span_frames. Track `channel` must be EMPTY
 * with lane 0 imported (LE_ERR_INVALID otherwise, and for a span outside
 * 1..max_loop_frames); 0 clears it. le_engine_commit_session then parks the
 * track at length / span laps and keeps the span, so a take recorded after a
 * retime reads at its own ratio on the recorded clock and follows the next
 * retime like the takes around it. Call after the take's lanes are imported
 * (a lane-0 le_engine_import_track_lane, or le_engine_import_layer of lane 0
 * ordinal 0, starts a new take and clears it) and before the commit.
 * Control thread. */
LE_EXPORT int32_t le_engine_import_span(le_engine* engine, int32_t channel,
                                        int32_t span_frames);

/* Sets the lap an imported take was played on (#854), as a Session saved it
 * from le_track_snapshot.anchor_lap. Track `channel` must be EMPTY with lane
 * 0 imported (LE_ERR_INVALID otherwise, and for a negative lap); 0 clears
 * it. le_engine_commit_session reduces it modulo the multiple it parks the
 * take at, so Play starts the take where it sat against the others. Call
 * after the take's lanes are imported (a lane-0 import starts a new take and
 * clears it) and before the commit. Control thread. */
LE_EXPORT int32_t le_engine_import_anchor(le_engine* engine, int32_t channel,
                                          int32_t anchor_lap);

/* Establishes the master loop at `base_frames` and parks every imported track
 * (EMPTY with a loaded length) STOPPED at its whole-loop multiple
 * (length / base_frames, or length / its imported span; a base/2 track is
 * the Sync half division). Restores exactly `loop_beats` musical beats
 * (denominator notes; #1168: a sub-bar loop a Divide left keeps its beats)
 * over that span; zero keeps the loop grid-free even when a tempo is known.
 * The caller restores tempo/source/signature before this commit, so a
 * whole-bar loop passes bars * ts_num. Does not infer beats from BPM or
 * change audio length. Requires base_frames > 0 and loop_beats in
 * 0..INT32_MAX/15, and every staged track a whole multiple of base_frames
 * or exactly base/2 (LE_ERR_INVALID otherwise, before anything is posted),
 * and every such track must fit the mode's span rule against base_frames
 * (le_engine_set_looper_mode; LE_ERR_MODE_MISMATCH otherwise). Free and Song have no shared loop (SEG-108): there the commit
 * takes base_frames 0 and loop_beats 0 (LE_ERR_INVALID for any other pair),
 * leaves the master dormant and parks every imported track STOPPED on its
 * own clock at its own length, one lap, without span or anchor. Posts one
 * command; returns LE_OK or an le_result error.
 */
LE_EXPORT int32_t le_engine_commit_session(le_engine* engine,
                                           int32_t base_frames,
                                           int32_t loop_beats);

/* Fade admission returns a nonzero request id only on LE_OK. Toggle resolves
 * the opposite target on the callback, with a full traversal of [seconds]:
 * finite, at least 0.01 and as long as asked, so a fade over several passes
 * of a long loop is never cut short.
 * Fade to moves the track to full level ([in] nonzero) or to silence. A track
 * already there or on its way is left as it is, its time included, and the
 * request succeeds, so a late or repeated one does no harm.
 * Install accepts amount/target 0..1; zero seconds requires amount == target.
 * All use bounded receipt storage and leave the image unchanged on refusal. */
LE_EXPORT int32_t le_engine_toggle_fade(le_engine* engine, int32_t channel,
                                       float seconds, uint64_t* request);
LE_EXPORT int32_t le_engine_fade_to(le_engine* engine, int32_t channel,
                                   int32_t in, float seconds,
                                   uint64_t* request);
LE_EXPORT int32_t le_engine_install_fade(le_engine* engine, int32_t channel,
                                        const le_fade_image* image,
                                        uint64_t* request);
/* Reverse (#1162): flips, or installs, the read direction of track
 * [channel]'s recorded material at its current position, click-free. Speed
 * and pitch are unchanged; a STOPPED track stays stopped and plays reversed
 * from its re-entry coordinate. Admission returns a nonzero request id only on
 * LE_OK; the callback decides and the receipt below carries its verdict.
 * Toggle refusals: LE_ERR_INVALID for a bad channel or a track that reads
 * EMPTY, RECORDING or OVERDUBBING; LE_ERR_NOT_READY while an arm or Count-in
 * launch is pending on the track (it may fire into OVERDUBBING before the
 * toggle lands) or when no receipt slot is free; LE_ERR_NOT_RUNNING when not
 * configured. Install accepts an EMPTY track that already holds imported
 * material (Session recall, before the commit) and otherwise refuses like
 * toggle. The callback refuses either (receipt LE_ERR_INVALID) while a punch
 * tail is still writing or the loop has no length. Overdubbing into a
 * reversed track is refused by le_engine_record with LE_ERR_REVERSED. */
LE_EXPORT int32_t le_engine_toggle_reverse(le_engine* engine, int32_t channel,
                                          uint64_t* request);
LE_EXPORT int32_t le_engine_install_reverse(le_engine* engine, int32_t channel,
                                           int32_t reversed, uint64_t* request);
/* Speed (#1179): plays every recorded track at numer/denom of its speed —
 * 1/2, 1/1, 2/1, 4/1 or 8/1 (anything else is LE_ERR_INVALID) — through one
 * fractional read head per track, click-free (each sounding track mixes its
 * old head out over ~10 ms); pitch follows the speed. The song clock, click,
 * quantize and capture are untouched. A request equal to the factor in force
 * is accepted and changes nothing. Admission returns a nonzero request id
 * only on LE_OK; the receipt below carries the callback's verdict.
 * Refusals: LE_ERR_NOT_READY while any track reads RECORDING or OVERDUBBING,
 * an arm or Count-in launch is pending, a count-in runs, or no receipt slot
 * is free (the callback refuses the same states with receipt
 * LE_ERR_NOT_READY, plus a punch-out tail still writing); LE_ERR_NOT_RUNNING
 * when not configured. While Speed is not 1x le_engine_record refuses a
 * record or punch-in with LE_ERR_TRANSFORMED. An empty loop has no speed:
 * a request while no track holds material is refused with LE_ERR_INVALID
 * (admission, or the receipt when the rig empties before it lands), as
 * Reverse refuses an empty track, so a host shows the factors unavailable
 * until a loop exists; and when the last track becomes empty, Speed returns
 * to 1x (le_snapshot shows it), so the next loop records. */
LE_EXPORT int32_t le_engine_set_speed(le_engine* engine, int32_t numer,
                                     int32_t denom, uint64_t* request);
/* Transpose (#1179 Part 3a): plays track [channel] as a pitch-shifted render
 * of its own takes at unchanged timing. The render is built off the audio
 * thread by the cache worker (about 30 ms after the last step, plus the
 * render); until it lands the track plays its dry take at true pitch and
 * le_track_snapshot.transpose_effective_st reads 0, then it crossfades to the
 * render at the same position. Step moves the stored pitch by [delta] (+1 or
 * -1); at +-12 the receipt is LE_ERR_CAPACITY and nothing changes. Install
 * sets [semitones] (-12..12; Session recall) and also accepts an EMPTY track
 * holding imported material. Refusals as Reverse's: LE_ERR_INVALID for a bad
 * channel or argument or a track that reads EMPTY (step), RECORDING or
 * OVERDUBBING; LE_ERR_NOT_READY while an arm or Count-in launch is pending or
 * no receipt slot is free. While a track's pitch is not 0 and Transpose is
 * not bypassed, le_engine_record refuses a punch-in with LE_ERR_TRANSFORMED. */
LE_EXPORT int32_t le_engine_transpose_step(le_engine* engine, int32_t channel,
                                          int32_t delta, uint64_t* request);
LE_EXPORT int32_t le_engine_install_transpose(le_engine* engine,
                                             int32_t channel,
                                             int32_t semitones,
                                             uint64_t* request);
/* Bypasses every track's Transpose (dry, stored pitches kept) or restores
 * it. Admitted whenever configured. */
LE_EXPORT int32_t le_engine_set_transpose_bypass(le_engine* engine,
                                                int32_t on,
                                                uint64_t* request);
/* Track [channel]'s Transpose source-render telemetry, the track cache
 * query's twin: `reason` LE_CACHE_REASON_BUDGET when the render does not fit
 * the cap and the track stays dry. */
LE_EXPORT int32_t le_engine_get_transpose_cache(le_engine* engine,
                                               int32_t channel,
                                               le_lane_cache_info* out);
/* One length edit of a track's material (#1168). Double repeats the image
 * ([old | old]); First half and Last half keep that half, ceil(len / 2) frames
 * each, so an odd length's halves share the middle frame. */
typedef enum le_length_edit {
  LE_LENGTH_DOUBLE = 0,
  LE_LENGTH_FIRST_HALF = 1,
  LE_LENGTH_LAST_HALF = 2,
} le_length_edit;

/* Doubles or halves track `channel` as one recoverable history entry (#1168).
 * Pitch and speed are unchanged; sparse material stays where it lies; a half
 * gets the loop seam's equal-gain fold from the material it omits. The
 * playhead keeps its phase in the kept material; a STOPPED track stays
 * stopped. The callback swaps image, length and clock in one drain; the
 * receipt below carries its verdict, and Undo/Redo restore the other image.
 * Lengths must fit the looper mode against the unchanged base, except that a
 * track holding the rig's only content re-clocks the master to its new length
 * at the unchanged tempo, keeping a whole bar count (Free/Song spans are
 * independent). Admission returns a nonzero request id
 * only on LE_OK. Refusals, all before any change: LE_ERR_NOT_RUNNING when not
 * configured; LE_ERR_INVALID for a bad channel or edit, a track that is not
 * PLAYING or STOPPED, or a half of a length below 2; LE_ERR_CAPACITY when the
 * result exceeds max_loop_frames or the pool has no slot; LE_ERR_MODE_MISMATCH
 * when it would not fit the mode, a re-clock would leave a fractional bar
 * count, the song plays at another tempo than the take was recorded at, or
 * the track is the crowned Sync/Band primary of other content;
 * LE_ERR_NOT_READY while the track captures, drains a layer, has an arm,
 * launch, pending state, clock or lane command or an unfiled length edit,
 * while the callback may still write its loop (a seam fold or punch tail), or
 * when no receipt slot is free. The callback refuses (receipt
 * LE_ERR_NOT_READY, or the verdict's own code when the rig changed) when the
 * loop's content changed after admission. */
LE_EXPORT int32_t le_engine_edit_length(le_engine* engine, int32_t channel,
                                        int32_t edit, uint64_t* request);

/* Follow tempo (#1179 Part 4a). With content on a beat grid, a song-tempo
 * change (le_engine_set_tempo, a tap pair) retimes the shared clock: the
 * master length becomes the recorded length scaled by recorded / new tempo
 * (rounded up to a whole number of the largest active Sync division), the
 * position keeps its phase, bars and beats keep their count, and every track
 * that follows reads its take at speed * take length / span, its pitch
 * following. A track that does not follow keeps its recorded speed, its lap
 * no longer the song lap, until the tempo returns. A take recorded at the
 * new tempo plays at its own speed. While a track plays at another span
 * than its take's, a punch-in on it is refused with LE_ERR_TRANSFORMED.
 * [channel] -1 sets the default every track inherits ([value] 0 keeps the
 * recorded speed, 1 follows; 0 until set); a track sets its override (-1
 * inherits the default). LE_ERR_INVALID for a bad channel or value. */
LE_EXPORT int32_t le_engine_set_follow_tempo(le_engine* engine,
                                            int32_t channel, int32_t value,
                                            uint64_t* request);
/* Quantize (SEG-306): moves the notes of a recorded loop onto the beat, by
 * [amount] percent of the way to the nearest line of [note] (a
 * le_quantize_note). The take is kept. The cache worker renders a corrected
 * copy, which the track crossfades to at the same position; until it lands the
 * take plays as recorded, or the copy of the setting before. The lines divide
 * the loop itself, so it needs a loop with a beat grid: in Free and Song, and
 * with no grid, a track plays as recorded. [channel] -1 sets the default
 * (LE_QUANTIZE_OFF until set); a track sets its own ([note] -1 inherits the
 * default and its amount). An overdub is heard as played until the loop it
 * leaves is corrected again. LE_ERR_INVALID for a bad channel, note or
 * amount. */
LE_EXPORT int32_t le_engine_set_loop_quantize(le_engine* engine,
                                              int32_t channel, int32_t note,
                                              int32_t amount,
                                              uint64_t* request);
/* Plays every track as recorded ([on] 1), its Quantize setting kept, or
 * corrected again (0). */
LE_EXPORT int32_t le_engine_set_loop_quantize_bypass(le_engine* engine,
                                                     int32_t on,
                                                     uint64_t* request);
/* Pitch across a retime (#1179 Part 4a-ii). A following track that plays
 * over another span than its take's either keeps its pitch (0 Unchanged,
 * the default): the cache worker renders the take time-stretched to the
 * span (with its Transpose pitch, one render) and the track crossfades to
 * it at the same position; until it lands (or when the cache cannot host
 * it) the take plays through the pitch bridge (#1675, engine_bridge.h), a
 * real-time WSOLA stretch: timing exact, its own pitch from the first frame
 * of the change. le_track_snapshot.pitch_effective_cents reports the pitch
 * the tempo puts on what sounds. A render within
 * 0.5 % of the span serves it (the head absorbs the rest), so a small tempo
 * move does not re-render. Or its pitch follows the ratio (1 Follows
 * speed), with no render. [channel] -1 sets the default ([value] 0/1); a
 * track sets its override (-1 inherits). LE_ERR_INVALID for a bad channel
 * or value. */
LE_EXPORT int32_t le_engine_set_pitch_mode(le_engine* engine, int32_t channel,
                                          int32_t value, uint64_t* request);
/* Consumes one completed Fade, Reverse, Speed, Transpose, length, Follow
 * tempo, Pitch, Quantize or Bounce result. Returns NOT_READY before callback
 * publication (a Bounce over a sounding effect tail lands only when the tail
 * has ended), INVALID for an absent/consumed/retired id; otherwise OK and
 * fills result. */
LE_EXPORT int32_t le_engine_read_request_result(le_engine* engine,
                                               uint64_t request,
                                               int32_t* result);

/* Read-only control-thread query: 1 when every successfully queued command
 * has been consumed (including rejected/no-op outcomes) and the callback has
 * published its resulting snapshot values; 0 while pending, unconfigured or
 * null. 0 too while le_engine_undo holds the undo of a clear, which a later
 * le_engine_get_snapshot posts. Acquire this before taking the snapshot for a
 * running-session save. Does not wait or drain. Direct atomic setters need no
 * command settlement; active capture and pending overdub layers still require
 * their own checks. */
LE_EXPORT int32_t le_engine_commands_settled(le_engine* engine);

/* ---- native USB MIDI input (foot-pedal control) ---- *
 *
 * A self-contained capture seam, independent of the audio engine lifecycle: it
 * enumerates the host's MIDI *input* ports, opens one, and pushes raw Note/CC
 * messages to a registered callback for the Dart controller pipeline to map
 * (CC 80-83 -> record/stop/undo/clear by default). Captured natively on all
 * three desktop OSes (CoreMIDI / ALSA sequencer / WinMM) so the footswitch ->
 * action latency stays tight and consistent.
 *
 * SysEx / real-time / aftertouch / pitch-bend / program-change are dropped at
 * the native layer, so the callback only ever sees Note On/Off and Control
 * Change. The OS MIDI callback does no allocation, locking, or blocking I/O on
 * its hot path (it parses + pushes to a lock-free SPSC ring); a drain step
 * invokes the callback off that thread. Entirely separate from the audio
 * command ring -- never a second producer on it. */

/* A MIDI input port discovered by le_midi_enumerate.
 *
 * `id` is a per-OS stable token for re-selecting the same device across replug:
 * the CoreMIDI kMIDIPropertyUniqueID (macOS), or the port name (ALSA, WinMM),
 * or "din:<path>" for the serial port (le_midi_set_serial_port).
 * `name` is the human-readable label. `is_default` marks a system-preferred
 * input where the OS exposes one (always 0 on ALSA/WinMM, which have none). */
typedef struct le_midi_info {
  char id[256];
  char name[256];
  int32_t is_default; /* 0/1 */
} le_midi_info;

/* Raw MIDI input callback: one Note On/Off or Control Change message.
 * `status` carries the message type in its high nibble and the channel in its
 * low nibble; `data1`/`data2` are the two data bytes (CC number/value or note/
 * velocity). `ts_us` is a per-OS monotonic capture timestamp in microseconds,
 * carried for future quantization (unused by the default control path).
 *
 * Invoked off the OS MIDI thread via the drain step. With Dart's
 * NativeCallable.listener the delivery is marshalled onto the isolate event
 * loop, so the registered function may run any Dart code. */
typedef void (*le_midi_event_cb)(uint8_t status, uint8_t data1, uint8_t data2,
                                 uint64_t ts_us);

/* Opaque MIDI capture handle (one open input port at a time). */
typedef struct le_midi le_midi;

/* Allocates a MIDI capture handle bound to the compiled-in per-OS backend.
 * Returns NULL on allocation failure or when no backend is available for the
 * platform. */
LE_EXPORT le_midi* le_midi_create(void);

/* Closes any open port and frees the handle. Safe to call with NULL. */
LE_EXPORT void le_midi_destroy(le_midi* m);

/* Enumerates the host's MIDI input ports into `out` (room for `max` entries),
 * writing the number filled into *count (clamped to `max`). Returns LE_OK, or
 * LE_ERR_INVALID for a null argument / non-positive `max`. Degrades to
 * *count = 0, LE_OK when the platform has no backend or no ports. Uses a
 * transient OS handle, so it is safe to call while a port is open. */
LE_EXPORT int32_t le_midi_enumerate(le_midi_info* out, int32_t max,
                                    int32_t* count);

/* Names the serial port behind the DIN sockets, e.g. "/dev/ttyAMA0"; "" or
 * NULL for none, as at first. Once named, and while it exists, both
 * enumerations list it first, as the input "MIDI In" and the output
 * "MIDI Out", both with the id "din:<path>". It runs at 31250 baud, and only
 * one input handle at a time can have it open. A port that is open stays open.
 * Call it on the thread that opens MIDI ports. Returns LE_OK, or
 * LE_ERR_INVALID for a path that is too long. */
LE_EXPORT int32_t le_midi_set_serial_port(const char* path);

/* Opens the input port whose `id` matches an `id` from le_midi_enumerate and
 * begins capture, delivering messages to `cb`. Re-opening switches the device
 * (the previous port is closed first), so this is idempotent for re-selection.
 * Returns LE_OK, LE_ERR_INVALID (null handle / cb), LE_ERR_DEVICE (port not
 * found or could not be opened, e.g. in use). */
LE_EXPORT int32_t le_midi_open(le_midi* m, const char* id,
                               le_midi_event_cb cb);

/* Stops capture and closes the open port. Idempotent (a no-op when nothing is
 * open). After it returns the callback registered by le_midi_open is guaranteed
 * not to be invoked again. Returns LE_OK or LE_ERR_INVALID (null handle).
 * A capture attached to an engine port (le_engine_attach_midi_input) is
 * detached first: the port's generation advances and it reads lost. Because
 * le_midi_open closes the current port before opening another, re-opening also
 * detaches; attach again after opening. */
LE_EXPORT int32_t le_midi_close(le_midi* m);

/* 1 while the open port still receives from its device, else 0. A device
 * unplugged and plugged back in is a new one: enumerate lists its id again,
 * and a capture opened before must be opened again. */
LE_EXPORT int32_t le_midi_connected(le_midi* m);

/* Whether the capture's backend thread runs at real-time priority (#1228):
 * 1 granted, -1 refused by the OS (no RTPRIO), 0 not applicable (no port
 * open, or a backend whose OS owns the thread, as CoreMIDI does). */
LE_EXPORT int32_t le_midi_priority_state(le_midi* m);

/* ---- the native MIDI input sink (#1228 Part 1; shared with #1197) ----
 *
 * An open capture can be attached to one of LE_MAX_MIDI_PORTS engine input
 * ports. Its OS MIDI thread then pushes every note, CC, pitch bend, channel
 * pressure, Timing Clock, Start, Continue, Stop and Song Position message,
 * stamped with a CLOCK_MONOTONIC time, into that port's ring, and the audio
 * thread drains the ring at the start of every block. Nothing in this path
 * passes through Dart; the Dart callback keeps receiving Note, CC and Program
 * exactly as before.
 *
 * Generations: each attach and detach advances the port's generation; events
 * pushed under an older one are dropped by the audio thread and counted
 * (le_snapshot.midi_in_stale). A push into a full ring sets the port's
 * overflow flag, counted once per block that finds it
 * (le_snapshot.midi_in_overflows), so a consumer can release whatever the
 * dropped messages would have released. A capture whose device disappears, or
 * that is closed while attached, marks its port lost (midi_in_lost counts
 * each such edge).
 *
 * Threading: attach, detach, le_midi_close/destroy and le_engine_destroy run
 * on one control thread and are not called concurrently. Detach and close
 * wait until no push is in flight, so when they return the capture can no
 * longer write the port; le_engine_destroy detaches every port first. */
#define LE_MAX_MIDI_PORTS 8

/* Attaches capture `m` to engine input port `port` (0..LE_MAX_MIDI_PORTS-1).
 * A capture already attached elsewhere moves; a capture already on `port` is
 * detached first. Returns LE_OK, or LE_ERR_INVALID for a null handle or a port
 * out of range. Valid whether or not the engine is configured or running. */
LE_EXPORT int32_t le_engine_attach_midi_input(le_engine* engine, le_midi* m,
                                              int32_t port);

/* Detaches whatever capture is on `port`. Returns LE_OK (also when nothing
 * was attached) or LE_ERR_INVALID for a null engine or a port out of range. */
LE_EXPORT int32_t le_engine_detach_midi_input(le_engine* engine,
                                              int32_t port);

/* ---- native USB MIDI output (foot-pedal LED feedback) ---- *
 *
 * The send side of the same transport, kept as a fully independent handle from
 * the input capture (le_midi above): a pedal binds one input source AND one
 * output destination of the same physical device, but the two are separate OS
 * ports with separate ids. This seam enumerates the host's MIDI *output* ports,
 * opens one, and sends raw MIDI bytes to it — short channel-voice / real-time
 * messages and System Exclusive alike. It has no callback, no ring, and no
 * worker thread: le_midi_out_send synchronously hands the bytes to the OS.
 *
 * segno uses it to push the pedal's LED state frames (checksummed 7-bit SysEx)
 * and the loop-top real-time pulse. The bytes are sent verbatim; framing,
 * 7-bit packing, and checksums are the Dart/firmware contract, not this layer's
 * concern. Reuses le_midi_info for enumeration (id/name/is_default). */

/* Opaque MIDI output handle (one open output port at a time). */
typedef struct le_midi_out le_midi_out;

/* Allocates a MIDI output handle bound to the compiled-in per-OS backend.
 * Returns NULL on allocation failure or when no backend is available for the
 * platform. */
LE_EXPORT le_midi_out* le_midi_out_create(void);

/* Closes any open port and frees the handle. Safe to call with NULL. */
LE_EXPORT void le_midi_out_destroy(le_midi_out* m);

/* Enumerates the host's MIDI output ports into `out` (room for `max` entries),
 * writing the number filled into *count (clamped to `max`). Returns LE_OK, or
 * LE_ERR_INVALID for a null argument / non-positive `max`. Degrades to
 * *count = 0, LE_OK when the platform has no backend or no ports. The `id`s
 * mirror the input seam's scheme (CoreMIDI unique id / ALSA client name / WinMM
 * device name) but address *destinations*, so an output id is not interchangeable
 * with an input id even for the same physical device. */
LE_EXPORT int32_t le_midi_out_enumerate(le_midi_info* out, int32_t max,
                                        int32_t* count);

/* Opens the output port whose `id` matches an `id` from le_midi_out_enumerate.
 * Re-opening switches the device (the previous port is closed first), so this is
 * idempotent for re-selection. Returns LE_OK, LE_ERR_INVALID (null handle),
 * LE_ERR_DEVICE (port not found or could not be opened). */
LE_EXPORT int32_t le_midi_out_open(le_midi_out* m, const char* id);

/* Closes the open output port. Idempotent (a no-op when nothing is open).
 * Returns LE_OK or LE_ERR_INVALID (null handle). */
LE_EXPORT int32_t le_midi_out_close(le_midi_out* m);

/* 1 while the open port still reaches its device, else 0. A device unplugged
 * and plugged back in is a new one: enumerate lists its id again, and an
 * output opened before must be opened again. Safe while the engine sends on
 * the output. */
LE_EXPORT int32_t le_midi_out_connected(le_midi_out* m);

/* Sends `len` raw MIDI bytes to the open port. `data` may be a short
 * channel-voice or System real-time message (1-3 bytes) or a complete System
 * Exclusive message (`0xF0` … `0xF7`); the backend routes long vs short
 * appropriately. The call is synchronous — the bytes are owned only for its
 * duration. Returns LE_OK, LE_ERR_INVALID (null handle / data, non-positive
 * len), or LE_ERR_DEVICE (no port open or the OS rejected the send). */
LE_EXPORT int32_t le_midi_out_send(le_midi_out* m, const uint8_t* data,
                                   int32_t len);

/* Gives open output `out` to the engine, as output `slot`
 * (0..LE_MAX_MIDI_OUTS-1), to send clock to (le_engine_set_clock_output).
 * Until it is detached the engine's own thread is its only writer: do not
 * call le_midi_out_send on it. An output attached elsewhere moves, and one
 * already on `slot` is detached. Returns LE_OK, LE_ERR_INVALID for a null
 * argument or a slot out of range, or LE_ERR_DEVICE when `out` is not open or
 * the thread could not start. Attach and detach, le_midi_out_open/close/
 * destroy and le_engine_destroy run on one control thread. */
LE_EXPORT int32_t le_engine_attach_midi_out(le_engine* engine, int32_t slot,
                                            le_midi_out* out);

/* Takes the output off `slot`, sending it the Stop it is owed. When this
 * returns the engine no longer uses it. le_midi_out_close, _destroy and
 * _open on an open handle, and le_engine_destroy, do this first. Returns
 * LE_OK (also when nothing was attached) or LE_ERR_INVALID. */
LE_EXPORT int32_t le_engine_detach_midi_out(le_engine* engine, int32_t slot);

/* ---- Shared render recipe (#1202): Bounce and Save selected audio ----
 *
 * Renders the selected recorded tracks offline, regardless of transport, Mute
 * and Solo, with their levels, pans, track gain, frozen Fade, direction, Pre
 * (the take, as printed) and Post processing, optionally the All tracks chain
 * (Mix FX), and never live inputs, monitors, click, output buses, output FX or
 * the master. One job per engine, run in slices on the wet cache's worker.
 * Lengths: the exact common cycle of the sources (at most 1024 beats, or 512
 * seconds without a tempo) or a chosen whole number of bars. Tails: Wrap
 * renders the window twice and keeps the second pass; Cut renders it once
 * from cold Post states. Output is interleaved stereo float. */
typedef enum le_render_tails {
  LE_RENDER_WRAP = 0,
  LE_RENDER_CUT = 1,
} le_render_tails;

typedef enum le_render_target {
  LE_RENDER_TARGET_MEMORY = 0, /* kept in the job (Bounce; le_engine_render_copy) */
  LE_RENDER_TARGET_FILE = 1,   /* a stereo float WAV published at `path` */
} le_render_target;

typedef enum le_render_method {
  LE_RENDER_COMMON_CYCLE = 0,
  LE_RENDER_CHOSEN_LENGTH = 1,
} le_render_method;

typedef enum le_render_state {
  LE_RENDER_NONE = 0,
  LE_RENDER_FREEZING = 1,
  LE_RENDER_STAGING = 2,
  LE_RENDER_RENDERING = 3,
  LE_RENDER_DONE = 4,
  LE_RENDER_FAILED = 5,
} le_render_state;

typedef struct le_render_request {
  uint32_t source_mask; /* bit t = track t */
  int32_t length_bars;  /* 0 = the common cycle */
  int32_t tails;        /* le_render_tails */
  int32_t mix_fx;       /* 1 = include the All tracks chain */
  int32_t target;       /* le_render_target */
  const char* path;     /* file target: the final path ("<path>.part" while
                         * writing) */
  int32_t max_frames;   /* 0 = no cap beyond the cycle cap; Bounce passes the
                         * destination's capacity */
} le_render_request;

typedef struct le_render_plan {
  int32_t frames;        /* the window, in frames */
  int32_t method;        /* le_render_method */
  int32_t beats_milli;   /* the window in beats x 1000 (0 without a tempo) */
  int32_t tempo_set;     /* 0 = no tempo: lengths read in seconds */
  uint32_t plugin_mask;  /* sources whose chains hold a hosted plugin, which
                          * renders dry */
  uint32_t faded_mask;   /* sources whose Fade amount is below unity */
  uint32_t pending_mask; /* sources heard through a not-yet-ready transform */
  uint32_t once_cut_mask; /* Once sources longer than a chosen length: only
                           * the part of their single pass inside the window
                           * sounds, none when it starts after the window */
} le_render_plan;

/* Admission only: the verdict and the plan, with no job. Returns LE_OK,
 * LE_ERR_NO_COMMON_CYCLE, LE_ERR_CAPACITY (over max_frames), LE_ERR_INVALID
 * (no sources, an empty source, a chosen length without a tempo, a file
 * target without a path), LE_ERR_NOT_READY (a source is recording or
 * overdubbing, counting a posted command that will make it so, or has a
 * layer in flight) or LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_render_measure(le_engine* engine,
                                           const le_render_request* request,
                                           le_render_plan* plan);

/* Starts the job: re-measures and posts LE_CMD_RENDER_FREEZE. Returns LE_OK
 * with *job set, any measure refusal, LE_ERR_ALREADY_RUNNING while a job
 * exists, LE_ERR_CAPACITY when the job's bytes exceed the recipe's own
 * budget (it never evicts the wet cache), LE_ERR_UNSUPPORTED without a
 * render worker, or a ring refusal. */
LE_EXPORT int32_t le_engine_render_begin(le_engine* engine,
                                         const le_render_request* request,
                                         uint32_t* job);

/* Progress of job `job`: *state (le_render_state), *permille (0..1000, one
 * scale over staging, then the render) and,
 * once FAILED, *result (LE_ERR_TRACKS_CHANGED, LE_ERR_CAPACITY,
 * LE_ERR_INVALID on an effect allocation failure, LE_ERR_DEVICE on a write
 * failure or a configure/stop that joined the worker; a file whose
 * directory sync alone failed is published and reads DONE). Also the staging
 * heartbeat: call it from the control thread until DONE or FAILED. Returns
 * LE_OK, or LE_ERR_INVALID for an unknown job. */
LE_EXPORT int32_t le_engine_render_poll(le_engine* engine, uint32_t job,
                                        int32_t* state, int32_t* permille,
                                        int32_t* result);

/* Copies a DONE memory result (interleaved stereo) into `out`. Returns the
 * frames copied (at most max_frames), or LE_ERR_INVALID / LE_ERR_NOT_READY. */
LE_EXPORT int32_t le_engine_render_copy(le_engine* engine, uint32_t job,
                                        float* out, int32_t max_frames);

/* Cancels and releases job `job` (any state). A file target leaves no
 * partial file. Returns LE_OK or LE_ERR_INVALID for an unknown job. */
LE_EXPORT int32_t le_engine_render_cancel(le_engine* engine, uint32_t job);

/* ---- Bounce (#1202) ----
 *
 * Installs a finished memory render (le_engine_render_begin with
 * LE_RENDER_TARGET_MEMORY) on one destination track in ONE callback drain:
 * the image as a stereo pair (lanes 0 and 1, image pans -1/+1, the other
 * lanes silent), its length and clock, STOPPED, and the destination's
 * processing reset — unity gain, unity lane levels, centred lane pans, mutes
 * off, Fade and direction reset, and the chains given here (empty when NULL).
 * `topology` (optional) is the destination's lane count, routing and mix,
 * applied first through the ordinary mix path; the reset values then win.
 * The destination's previous state becomes one LE_HIST_BOUNCE history entry;
 * le_engine_bounce_recover undoes or redoes it whole.
 *
 * Clear sources (keep_sources 0) clears every source other than the
 * destination in the same drain, so the result takes over from them on one
 * frame. It starts PLAYING when a source was playing and not muted, else it
 * waits STOPPED. The sources and the destination move as one group from then
 * on: le_engine_bounce_recover brings them all back, or takes them all away
 * again, in one drain. Nothing is erased: every cleared source keeps its take
 * and its layers behind a Clear restore point.
 *
 * An import (SEG-225) puts the audio of a decoded file on an EMPTY track the
 * same way, from `buffer` in place of a render. Its topology's levels, pans and
 * chains stay as given: only the stereo pair's image pans are set. A mute ends,
 * as for a recording. Where the
 * shared loop is free to be defined, as for a first recording, the import
 * defines it. Undoing it empties the track, through the same call as a Bounce. */
typedef struct le_bounce_request {
  uint32_t job;          /* a DONE memory render; 0 for an import */
  int32_t destination;   /* the track that receives the result */
  int32_t keep_sources;  /* 0: clear the sources, the destination aside */
  const le_mix_settings* topology; /* NULL: keep lane count and routing */
  const le_fx_recipe* lane_fx; /* lane_fx_count recipes; NULL: empty chains */
  int32_t lane_fx_count;
  const le_fx_recipe* track_fx; /* NULL: an empty track chain */
  /* An import only (SEG-225), else NULL and 0. */
  const le_backing_buffer* buffer; /* stereo at the engine rate; copied before
                                    * the call returns, so the caller keeps it */
  int32_t length_frames; /* the take's length: silence follows a shorter file.
                          * 0: the file's own */
  int32_t bars; /* > 0: the take is this many bars, which sets the tempo; only
                 * where no other track holds or needs the loop. 0 leaves the
                 * tempo to the rule a first recording follows */
} le_bounce_request;

/* Admits a bounce. Returns LE_OK with *request (read the callback outcome
 * with le_engine_read_request_result), LE_ERR_NOT_READY (the render is not a
 * finished memory job, or the destination or a source to clear is busy:
 * capturing, armed, a pending command, a layer in flight, a previous bounce
 * not yet filed, or a full undo stack), LE_ERR_TRACKS_CHANGED (a source
 * changed after the render froze it), LE_ERR_MODE_MISMATCH (the length does
 * not fit the loop mode), LE_ERR_CAPACITY (no slot or buffer) or
 * LE_ERR_INVALID. A refusal, here or by the callback, changes no track, and
 * so does a device lost before the callback applied it. The history entries
 * are filed when the outcome is collected (the next le_engine_drain_events
 * after the callback applied).
 *
 * An import also returns LE_ERR_NOT_READY (its track is not empty, or another
 * one is recording or waiting to record the take that defines the loop),
 * LE_ERR_TOO_LONG (the file is longer than length_frames: it is never cut),
 * LE_ERR_TRACKS_CHANGED (`bars` beside another take), LE_ERR_EXTERNAL_CLOCK
 * (`bars` under an external clock that is not synced, or that runs at another
 * tempo than they give) and LE_ERR_INVALID (another sample rate, or
 * bars at a tempo outside 30..300 BPM). */
LE_EXPORT int32_t le_engine_bounce(le_engine* engine,
                                   const le_bounce_request* request,
                                   uint64_t* receipt);

typedef struct le_bounce_recover_request {
  int32_t destination;
  int32_t redo;          /* 0: undo the bounce on top of the undo stack;
                          * 1: redo the one on top of the redo stack */
  const le_mix_settings* topology; /* the side being restored */
  const le_fx_recipe* lane_fx;     /* its chains; NULL: empty */
  int32_t lane_fx_count;
  const le_fx_recipe* track_fx;
} le_bounce_recover_request;

/* Undoes or redoes a whole bounce in one callback drain. Plain le_engine_undo
 * and le_engine_redo refuse a BOUNCE entry on top, and a source's Clear that
 * belongs to one (LE_ERR_INVALID), so no path restores part of one. Returns
 * LE_OK with *receipt, LE_ERR_INVALID (no bounce on top),
 * LE_ERR_TRACKS_CHANGED (a newer edit on the destination or on a cleared
 * source comes first), LE_ERR_NOT_READY (busy, as le_engine_bounce),
 * LE_ERR_MODE_MISMATCH or a ring refusal. */
LE_EXPORT int32_t le_engine_bounce_recover(
    le_engine* engine, const le_bounce_recover_request* request,
    uint64_t* receipt);

/* Asks the bounce, or the undo or redo of one, still on its way to `channel`
 * (its destination or a source) to end without changing any track: one that
 * waits for the destination's effect tails can take seconds. Its receipt then
 * reads LE_ERR_TRACKS_CHANGED, or LE_OK when the callback had already applied
 * it. Returns LE_OK when asked, LE_ERR_INVALID when none is on its way. */
LE_EXPORT int32_t le_engine_bounce_withdraw(le_engine* engine,
                                            int32_t channel);

/* The Bounce that owns the entry on top of `channel`'s undo stack (`redo` 0)
 * or redo stack (1), whichever of its tracks that is. */
typedef struct le_bounce_group {
  int32_t destination; /* what le_engine_bounce_recover takes */
  int32_t source_mask; /* the sources it cleared; 0 when it kept them */
  int32_t whole; /* 1: it is the newest step on every one of its tracks; 0: a
                  * newer edit on one of them comes first */
} le_bounce_group;

/* LE_OK with *out, or LE_ERR_INVALID when no Bounce owns that entry. A group
 * that can no longer move whole ends by itself: a new take over a cleared
 * source, or a destination whose history was dropped, leaves every other
 * cleared source with an ordinary Clear that le_engine_undo restores. */
LE_EXPORT int32_t le_engine_bounce_group(le_engine* engine, int32_t channel,
                                         int32_t redo, le_bounce_group* out);
/* ---- Instrument slots and notes (#1197) ----------------------------------- *
 *
 * Up to LE_MAX_INSTRUMENTS instruments, each playing one of the
 * LE_SYNTH_PATCHES patches into its own mono bus, rendered inside the audio
 * callback after the command drain. Patch changes and notes travel on two
 * single-producer rings drained at block start in the order they were
 * posted: note-ons and patch changes (LE_INST_EVENT_CAPACITY) and a reserved
 * lane for releases (LE_INST_RELEASE_CAPACITY), so a burst of note-ons can
 * never crowd out a note-off, and a note posted after its instrument was set
 * always meets that patch. A slot's three parameters are continuous controls
 * read once per block. All of these are control-thread calls (one producer,
 * like every command). */

#define LE_INST_EVENT_CAPACITY 256    /* note-on ring slots (one kept empty) */
#define LE_INST_RELEASE_CAPACITY 1024 /* release ring slots (one kept empty) */

/* Gives instrument `slot` patch `patch` (0..LE_SYNTH_PATCHES-1, or -1 for
 * none) with `params` (three 0..100 values, or NULL for the patch's
 * defaults). A changed patch fades the slot's voices out. Returns LE_OK,
 * LE_ERR_INVALID (bad slot or parameter), LE_ERR_UNKNOWN_PATCH,
 * LE_ERR_CAPACITY (the note-on ring is full: nothing changed, retry) or
 * LE_ERR_NOT_RUNNING before configure. */
LE_EXPORT int32_t le_engine_set_instrument(le_engine* engine, int32_t slot,
                                           int32_t patch, const float* params);

/* Sets family parameter `param` (0..2) of `slot` to `value` (0..100, clamped),
 * applied from the next block. Returns LE_OK, LE_ERR_INVALID,
 * LE_ERR_NO_INSTRUMENT (the slot has no patch) or LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_set_instrument_param(le_engine* engine, int32_t slot,
                                                 int32_t param, float value);

/* Gives the notes of all instruments together, with the instruments' own
 * effects, `ns_per_frame` nanoseconds of the audio thread's time for each frame
 * (SEG-341). The engine measures what they take and keeps as many as fit: when
 * one more does not, the oldest fades and the new one starts a few milliseconds
 * later. One note always plays. 0, the default after configure, sets no limit:
 * every note starts at once. Returns LE_OK, LE_ERR_INVALID (below 0) or
 * LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_set_notes_room(le_engine* engine, int32_t ns_per_frame);

/* Fades every voice of `slot` out (its definition was removed). Returns
 * LE_OK, LE_ERR_INVALID or LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_reset_instrument(le_engine* engine, int32_t slot);

/* Starts `note` (0..127) at `velocity` (1..127) on `slot` for `origin` (the
 * caller's identity for the note; its release names the same origin).
 * Returns LE_OK, LE_ERR_INVALID, LE_ERR_NO_INSTRUMENT (the slot has no
 * patch), LE_ERR_CAPACITY (the note-on ring is full, keeping its last
 * LE_MAX_INSTRUMENTS slots for patch changes: the note is not played and is
 * counted in instrument_events_refused) or LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_instrument_note_on(le_engine* engine, int32_t slot,
                                               uint32_t origin, int32_t note,
                                               int32_t velocity);

/* One origin, one sounding note: a note-on for an origin whose voice is
 * still held on that slot replaces it (the repeated-strike rule; a voice
 * held on only by sustain rings on). A chord with one identity goes through
 * here instead: `count` (1..LE_INST_CHORD_NOTES) notes started together
 * for `origin`, released together by its note-off. All or nothing: returns
 * LE_OK, LE_ERR_INVALID, LE_ERR_NO_INSTRUMENT, LE_ERR_CAPACITY (no room
 * for every note; nothing is played, one refusal is counted) or
 * LE_ERR_NOT_RUNNING. */
#define LE_INST_CHORD_NOTES 8
LE_EXPORT int32_t le_engine_instrument_chord_on(le_engine* engine,
                                                int32_t slot, uint32_t origin,
                                                const int32_t* notes,
                                                int32_t count,
                                                int32_t velocity);

/* Releases every voice started for `origin`, on every instrument. Rides the
 * reserved release lane. Returns LE_OK, LE_ERR_CAPACITY (the release lane is
 * full: the caller must retry, never drop it) or LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_instrument_note_off(le_engine* engine,
                                                uint32_t origin);

/* Adds (`on` 1) or removes (0) sustain contributor `origin` on `slot`: a
 * pedal or external switch holding sustain. Released notes ring until every
 * contributor, these and each port's CC64, lets go. Adding rides the note-on
 * ring (LE_ERR_CAPACITY like a note-on), removing rides the release lane
 * (LE_ERR_CAPACITY only when it is full: retry, never drop). Returns LE_OK,
 * LE_ERR_INVALID, LE_ERR_NO_INSTRUMENT (adding on an empty slot) or
 * LE_ERR_NOT_RUNNING. Control-thread origins share a space of their own:
 * they never collide with a MIDI port's notes. */
LE_EXPORT int32_t le_engine_instrument_sustain(le_engine* engine, int32_t slot,
                                               uint32_t origin, int32_t on);

/* ---- Instrument devices (SEG-109) --------------------------------------- *
 *
 * A slot plays a Segno patch (le_engine_set_instrument) or a device: a
 * synthesizer with its own parameter set, rendered in stereo. Drift (the
 * first, docs/plan/2026-11-25-feat-ableton-drift-plan.md) takes the
 * parameters of a Live Drift preset in the units the preset stores them in
 * (Hz, seconds, linear gain, octaves, semitones, -1..1 amounts, 0/1
 * switches, enum indices in Live's order), indexed by le_drift_param. Notes,
 * chords, sustain, the MIDI routes, Cut and Reset reach a device slot as
 * they reach a patch slot. */

#define LE_INST_DEVICE_NONE 0
#define LE_INST_DEVICE_DRIFT 1
#define LE_INST_DEVICE_OPERATOR 2
#define LE_INST_DEVICE_MELD 3
#define LE_INST_DEVICE_ANALOG 4
#define LE_INST_DEVICE_ELECTRIC 5
#define LE_INST_DEVICE_TENSION 6
#define LE_INST_DEVICE_COLLISION 7
#define LE_INST_DEVICE_WAVETABLE 8
#define LE_INST_DEVICE_SAMPLER 9
#define LE_INST_DEVICE_IMPULSE 10
#define LE_INST_DEVICE_RACK 11
#define LE_INST_DEVICE_DRUM_SAMPLER 12

typedef enum le_drift_param {
  LE_DRIFT_OSC1_TYPE = 0,      /* 0..6: Sine, Triangle, Shark Tooth, Saturated,
                                * Saw, Pulse, Rectangle */
  LE_DRIFT_OSC1_SHAPE,         /* 0..1 */
  LE_DRIFT_OSC1_SHAPE_MOD,     /* -1..1 */
  LE_DRIFT_OSC1_SHAPE_MOD_SOURCE, /* 0..7, le_drift mod sources */
  LE_DRIFT_OSC1_TRANSPOSE,     /* octaves, -2..3 */
  LE_DRIFT_OSC2_TYPE,          /* 0..4: Sine, Triangle, Saturated, Saw,
                                * Rectangle */
  LE_DRIFT_OSC2_DETUNE,        /* semitones, -7..7 */
  LE_DRIFT_OSC2_TRANSPOSE,     /* octaves, -3..2 */
  LE_DRIFT_OSC1_GAIN,          /* linear, 0..1.995 */
  LE_DRIFT_OSC1_ON,            /* 0/1 */
  LE_DRIFT_OSC2_GAIN,          /* linear, 0..1.995 */
  LE_DRIFT_OSC2_ON,            /* 0/1 */
  LE_DRIFT_NOISE_GAIN,         /* linear, 0..1.995 */
  LE_DRIFT_NOISE_ON,           /* 0/1 */
  LE_DRIFT_FILTER_TYPE,        /* 0: I (12 dB), 1: II */
  LE_DRIFT_FILTER_FREQ,        /* Hz, 20..20000 */
  LE_DRIFT_FILTER_RES,         /* 0..1.01 */
  LE_DRIFT_FILTER_TRACKING,    /* 0..1 */
  LE_DRIFT_FILTER_HP_FREQ,     /* Hz, 10..20480 */
  LE_DRIFT_FILTER_MOD_SOURCE1, /* 0..7 */
  LE_DRIFT_FILTER_MOD_AMOUNT1, /* -1..1 */
  LE_DRIFT_FILTER_MOD_SOURCE2, /* 0..7 */
  LE_DRIFT_FILTER_MOD_AMOUNT2, /* -1..1 */
  LE_DRIFT_FILTER_OSC1_THROUGH, /* 0/1: oscillator 1 passes the filters */
  LE_DRIFT_FILTER_OSC2_THROUGH, /* 0/1 */
  LE_DRIFT_FILTER_NOISE_THROUGH, /* 0/1 */
  LE_DRIFT_ENV1_ATTACK,        /* seconds, 0..60 */
  LE_DRIFT_ENV1_DECAY,         /* seconds, 0.005..60 */
  LE_DRIFT_ENV1_SUSTAIN,       /* 0..1 */
  LE_DRIFT_ENV1_RELEASE,       /* seconds, 0.01..60 */
  LE_DRIFT_ENV2_ATTACK,
  LE_DRIFT_ENV2_DECAY,
  LE_DRIFT_ENV2_SUSTAIN,
  LE_DRIFT_ENV2_RELEASE,
  LE_DRIFT_ENV2_CYCLING,       /* 0/1: Envelope 2 is the cycling envelope */
  LE_DRIFT_CYC_MODE,           /* 0..3: rate in Hz, ratio, time, sync */
  LE_DRIFT_CYC_RATE,           /* Hz, 0.17..1700 */
  LE_DRIFT_CYC_RATIO,          /* x note frequency, 0.25..16 */
  LE_DRIFT_CYC_TIME,           /* seconds per cycle, 0.1..60 */
  LE_DRIFT_CYC_SYNCED_RATE,    /* 0..21: tempo division */
  LE_DRIFT_CYC_MIDPOINT,       /* 0..1 (Tilt) */
  LE_DRIFT_CYC_HOLD,           /* 0..1 */
  LE_DRIFT_LFO_MODE,           /* 0..3: rate in Hz, ratio, time, sync */
  LE_DRIFT_LFO_SHAPE,          /* 0..8 */
  LE_DRIFT_LFO_RATE,           /* Hz, 0.17..1700 */
  LE_DRIFT_LFO_RATIO,          /* x note frequency, 0.25..16 */
  LE_DRIFT_LFO_TIME,           /* seconds per cycle, 0.1..60 */
  LE_DRIFT_LFO_SYNCED_RATE,    /* 0..21 */
  LE_DRIFT_LFO_AMOUNT,         /* 0..1 */
  LE_DRIFT_LFO_MOD_SOURCE,     /* 0..7 */
  LE_DRIFT_LFO_MOD_AMOUNT,     /* -1..1 */
  LE_DRIFT_LFO_RETRIGGER,      /* 0/1 */
  LE_DRIFT_PITCH_MOD_SOURCE1,  /* 0..7 */
  LE_DRIFT_PITCH_MOD_AMOUNT1,  /* -1..1 */
  LE_DRIFT_PITCH_MOD_SOURCE2,  /* 0..7 */
  LE_DRIFT_PITCH_MOD_AMOUNT2,  /* -1..1 */
  LE_DRIFT_MATRIX_SOURCE1,     /* 0..7 */
  LE_DRIFT_MATRIX_TARGET1,     /* 0..11, 0 = none */
  LE_DRIFT_MATRIX_AMOUNT1,     /* -1..1 */
  LE_DRIFT_MATRIX_SOURCE2,
  LE_DRIFT_MATRIX_TARGET2,
  LE_DRIFT_MATRIX_AMOUNT2,
  LE_DRIFT_MATRIX_SOURCE3,
  LE_DRIFT_MATRIX_TARGET3,
  LE_DRIFT_MATRIX_AMOUNT3,
  LE_DRIFT_VOICE_MODE,         /* 0..3: Poly, Mono, Stereo, Unison */
  LE_DRIFT_VOICE_COUNT,        /* 0..4 */
  LE_DRIFT_MONO_DEPTH,         /* 0..1 (Thickness) */
  LE_DRIFT_STEREO_DEPTH,       /* 0..1 (Spread) */
  LE_DRIFT_UNISON_DEPTH,       /* 0..1 (Strength) */
  LE_DRIFT_DRIFT_DEPTH,        /* 0..1 */
  LE_DRIFT_GLIDE,              /* seconds, 0..2 */
  LE_DRIFT_LEGATO,             /* 0/1 */
  LE_DRIFT_PITCH_BEND_RANGE,   /* semitones, 0..12 */
  LE_DRIFT_VOL_VEL,            /* 0..1 */
  LE_DRIFT_VOLUME,             /* 0..1 */
  LE_DRIFT_TRANSPOSE,          /* semitones, -48..48 */
  LE_DRIFT_RESET_OSC_PHASE,    /* 0/1 */
  LE_DRIFT_HIQUALITY,          /* 0/1 */
  LE_DRIFT_SERIAL_NUMBER,      /* 0..8388607: the preset's SerialNumber,
                                * which picks Drift Depth's per-voice
                                * tuning */
  LE_DRIFT_PARAMS
} le_drift_param;

/* Operator (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md,
 * "Operator: behavior"): four operators in eleven algorithms, a filter, a
 * shaper, an LFO and a pitch envelope, in the units its presets store (ms,
 * Hz, linear gain, percent, semitones, enum indices in Live's order). The
 * parameters are four operator blocks (LE_OPERATOR_OP), then the device's
 * own. */

/* One envelope's fields, in this order, wherever an Operator envelope sits. */
enum {
  LE_OPERATOR_ENV_ATTACK_TIME = 0, /* ms, 0.1..20000 */
  LE_OPERATOR_ENV_ATTACK_LEVEL,    /* the initial level (linear) */
  LE_OPERATOR_ENV_ATTACK_SLOPE,    /* -1..1 */
  LE_OPERATOR_ENV_DECAY_TIME,      /* ms, 1..60000 */
  LE_OPERATOR_ENV_DECAY_LEVEL,     /* the peak level */
  LE_OPERATOR_ENV_DECAY_SLOPE,
  LE_OPERATOR_ENV_SUSTAIN,
  LE_OPERATOR_ENV_RELEASE_TIME,    /* ms, 1..60000 */
  LE_OPERATOR_ENV_RELEASE_LEVEL,   /* the end level */
  LE_OPERATOR_ENV_RELEASE_SLOPE,
  LE_OPERATOR_ENV_LOOP_MODE,       /* 0..4: None, Loop, Beat, Sync, Trigger */
  LE_OPERATOR_ENV_LOOP_TIME,       /* ms, 0.2..20000 */
  LE_OPERATOR_ENV_REPEAT,          /* 0..14: 1/48 .. 4 bars */
  LE_OPERATOR_ENV_TIME_VEL,        /* %, -100..100 */
  LE_OPERATOR_ENV_FIELDS
};

/* One operator's fields. */
enum {
  LE_OPERATOR_OP_ON = 0,        /* 0/1 */
  LE_OPERATOR_OP_WAVE,          /* 0..22: Sine .. Noise White, User */
  LE_OPERATOR_OP_VOLUME,        /* linear, 0..1 */
  LE_OPERATOR_OP_COARSE,        /* 0..48 (0 is a ratio of 0.5) */
  LE_OPERATOR_OP_FINE,          /* thousandths of the ratio, 0..1000 */
  LE_OPERATOR_OP_FIXED_ON,      /* 0/1 */
  LE_OPERATOR_OP_FIXED_FREQ,    /* Hz, 1..2000 */
  LE_OPERATOR_OP_FIXED_MULTI,   /* 0..5: x0, x0.001 .. x10 */
  LE_OPERATOR_OP_VEL_COARSE,    /* %, -100..100 */
  LE_OPERATOR_OP_VEL_COARSE_QUANTIZED, /* 0/1 */
  LE_OPERATOR_OP_PHASE,         /* %, 0..100 */
  LE_OPERATOR_OP_RETRIGGER,     /* 0/1 */
  LE_OPERATOR_OP_LFO_ON,        /* 0/1 */
  LE_OPERATOR_OP_PITCH_ENV_ON,  /* 0/1 */
  LE_OPERATOR_OP_VEL_SCALE,     /* %, -100..100 */
  LE_OPERATOR_OP_KEY_SCALE,     /* %, -100..100 */
  LE_OPERATOR_OP_FEEDBACK,      /* %, 0..100 */
  LE_OPERATOR_OP_ENV,           /* LE_OPERATOR_ENV_FIELDS fields */
  LE_OPERATOR_OP_USER_COUNT = LE_OPERATOR_OP_ENV + LE_OPERATOR_ENV_FIELDS,
                                /* 0..2: 16, 32, 64 drawn harmonics */
  LE_OPERATOR_OP_USER_EXPANSION, /* 0..5 */
  LE_OPERATOR_OP_USER_NORMALIZE, /* 0/1 */
  LE_OPERATOR_OP_USER_HARMONIC,  /* 64 fields, 0..1 */
  LE_OPERATOR_OP_FIELDS = LE_OPERATOR_OP_USER_HARMONIC + 64
};

/* Operator `op` (0..3: A..D), field `field`. */
#define LE_OPERATOR_OP(op, field) ((op) * LE_OPERATOR_OP_FIELDS + (field))

/* A modulation route's destination (LE_OPERATOR_LFO_DEST, the pitch
 * envelope's, the MIDI routes'): 0 Off, 1..4 OSC Volume A..D, 5 Crossfade
 * A/C, 6 Crossfade B/D, 7 Feedback, 8 Fixed Frequency, 9 FM Drive, 10 Filter
 * Freq, 11 Filter Q (legacy), 12 Filter Res, 13 Filter Morph, 14 Filter
 * Drive, 15 Filter Envelope Amount, 16 Shaper Drive, 17 LFO Rate, 18 LFO
 * Amount, 19 Pitch Envelope Amount, 20 Volume, 21 Panorama, 22 Tone, 23 Time.
 * The MIDI route sources, in order: velocity, key, aftertouch, pitch bend,
 * mod wheel; two routes each. */
#define LE_OPERATOR_DESTS 24
#define LE_OPERATOR_ROUTE_SOURCES 5

typedef enum le_operator_param {
  LE_OPERATOR_ALGORITHM = 4 * LE_OPERATOR_OP_FIELDS, /* 0..10 */
  LE_OPERATOR_VOICES,           /* 0..15: 1..8, 10, 12, 14, 16, 20, 24, 32, 48 */
  LE_OPERATOR_RETRIGGER_MODE,   /* 0/1: a repeated note takes its own voice */
  LE_OPERATOR_INTERPOLATION,    /* 0/1: linear wave lookup */
  LE_OPERATOR_ANTIALIAS,        /* 0/1 */
  LE_OPERATOR_TRANSPOSE,        /* semitones, -48..48 */
  LE_OPERATOR_PITCH_BEND_RANGE, /* semitones, 0..24 */
  LE_OPERATOR_VOLUME,           /* linear, 0..1.995 */
  LE_OPERATOR_PAN,              /* -1..1 */
  LE_OPERATOR_PAN_KEY,          /* %, 0..100 */
  LE_OPERATOR_PAN_RANDOM,       /* %, 0..100 */
  LE_OPERATOR_TONE,             /* 0..1 */
  LE_OPERATOR_SPREAD,           /* %, 0..100 */
  LE_OPERATOR_GLIDE_ON,         /* 0/1 */
  LE_OPERATOR_GLIDE_TIME,       /* ms, 0.1..10000 */
  LE_OPERATOR_LFO_ON,           /* 0/1 */
  LE_OPERATOR_LFO_TYPE,         /* 0..6: Sine, Square, Triangle, Saw Up, Saw
                                 * Down, S&H, Noise */
  LE_OPERATOR_LFO_RANGE,        /* 0..2: Low, High, Sync */
  LE_OPERATOR_LFO_RATE,         /* note-like 0..127 */
  LE_OPERATOR_LFO_SYNCED_RATE,  /* 0..14: 1/48 .. 4 bars */
  LE_OPERATOR_LFO_RATE_KEY,     /* 0..1 */
  LE_OPERATOR_LFO_RETRIGGER,    /* 0/1 */
  LE_OPERATOR_LFO_AMOUNT,       /* 0..1 */
  LE_OPERATOR_LFO_AMOUNT_A,     /* %, 0..100 */
  LE_OPERATOR_LFO_AMOUNT_VEL,   /* -1..1 */
  LE_OPERATOR_LFO_PITCH_ENV_ON, /* 0/1: the rate follows the pitch envelope */
  LE_OPERATOR_LFO_DEST,         /* 0..23 */
  LE_OPERATOR_LFO_DEST_AMOUNT,  /* %, -100..100 */
  LE_OPERATOR_LFO_ENV,          /* LE_OPERATOR_ENV_FIELDS fields */
  LE_OPERATOR_PITCH_ENV_ON = LE_OPERATOR_LFO_ENV + LE_OPERATOR_ENV_FIELDS,
  LE_OPERATOR_PITCH_ENV_AMOUNT,   /* -1..1 */
  LE_OPERATOR_PITCH_ENV_AMOUNT_A, /* %, 0..100 */
  LE_OPERATOR_PITCH_ENV_DEST,     /* 0..23 */
  LE_OPERATOR_PITCH_ENV_DEST_AMOUNT, /* %, -100..100 */
  LE_OPERATOR_PITCH_ENV,          /* levels in semitones, -48..48 */
  LE_OPERATOR_ENV_TIME = LE_OPERATOR_PITCH_ENV + LE_OPERATOR_ENV_FIELDS,
                                  /* %, -100..100 */
  LE_OPERATOR_ENV_TIME_KEY,       /* %, -100..100 */
  LE_OPERATOR_ENV_TIME_ATTACK,    /* 0/1, stored without effect: Live scales the
                                   * attack either way */
  LE_OPERATOR_FILTER_ON,          /* 0/1 (off bypasses the shaper too) */
  LE_OPERATOR_FILTER_TYPE,        /* 0..4: LP, HP, BP, Notch, Morph */
  LE_OPERATOR_FILTER_CIRCUIT_LPHP, /* 0..4: Clean, OSR, MS2, SMP, PRD */
  LE_OPERATOR_FILTER_CIRCUIT_BPNOMO, /* 0..1: Clean, OSR */
  LE_OPERATOR_FILTER_SLOPE,       /* 0/1: 12 or 24 dB */
  LE_OPERATOR_FILTER_FREQ,        /* Hz, 30..18500 */
  LE_OPERATOR_FILTER_RES,         /* 0..1.25 */
  LE_OPERATOR_FILTER_MORPH,       /* 0..1 */
  LE_OPERATOR_FILTER_DRIVE,       /* dB, 0..24 */
  LE_OPERATOR_FILTER_VEL,         /* %, -100..100 */
  LE_OPERATOR_FILTER_KEY,         /* %, -200..100 */
  LE_OPERATOR_FILTER_ENV_AMOUNT,  /* %, -100..100 */
  LE_OPERATOR_FILTER_LFO_ON,      /* 0/1 */
  LE_OPERATOR_FILTER_ENV,         /* LE_OPERATOR_ENV_FIELDS fields */
  LE_OPERATOR_SHAPER_TYPE = LE_OPERATOR_FILTER_ENV + LE_OPERATOR_ENV_FIELDS,
                                  /* 0..4: Off, Soft, Hard, Sine, 4-Bit */
  LE_OPERATOR_SHAPER_DRY_WET,     /* %, 0..100 */
  LE_OPERATOR_SHAPER_DRIVE,       /* dB, -12..12 */
  LE_OPERATOR_ROUTE_NEUTRAL_KEY,  /* 0..127 */
  LE_OPERATOR_ROUTE,              /* per source, two routes of (destination,
                                   * amount %), 20 fields */
  LE_OPERATOR_PARAMS = LE_OPERATOR_ROUTE + LE_OPERATOR_ROUTE_SOURCES * 4
} le_operator_param;

/* Meld (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md, "Meld:
 * behavior"): two engines (A, B), each an oscillator of 25 types, a filter of
 * 17, an amplitude and a modulation envelope and two LFOs, then the voice's
 * drive and limiter, in the units its presets store (seconds, Hz, dB, -1..1
 * amounts, enum indices in Live's order). The parameters are two engine
 * blocks (LE_MELD_ENGINE), the device's own, then the modulation matrix. */

/* One engine's fields. */
enum {
  LE_MELD_E_ON = 0,             /* 0/1 */
  LE_MELD_E_OSC_TYPE,           /* 0..24 (meld_osc.h) */
  LE_MELD_E_OSC_MACRO1,         /* 0..1 */
  LE_MELD_E_OSC_MACRO2,         /* 0..1 */
  LE_MELD_E_KEYTRACK,           /* 0/1: off plays C3 */
  LE_MELD_E_TRANSPOSE,          /* semitones, -12..12 */
  LE_MELD_E_SCALE_DEGREES,      /* -48..48 (semitones without a scale) */
  LE_MELD_E_OCTAVES,            /* -3..3 */
  LE_MELD_E_DETUNE,             /* semitones, -0.5..0.5 */
  LE_MELD_E_OSC_USE_SCALE,      /* 0/1, stored: Segno sends no scale */
  LE_MELD_E_RESET,              /* 0/1: the phase restarts at each note */
  LE_MELD_E_RESET_OFFSET,       /* 0/1: ... at the voice's spread offset */
  LE_MELD_E_FILTER_ON,          /* 0/1 */
  LE_MELD_E_FILTER_TYPE,        /* 0..16 (meld_filter.h) */
  LE_MELD_E_FILTER_FREQ,        /* Hz, 20..20480 */
  LE_MELD_E_FILTER_MACRO1,      /* 0..1 */
  LE_MELD_E_FILTER_MACRO2,      /* 0..1 */
  LE_MELD_E_FILTER_USE_SCALE,   /* 0/1, stored */
  LE_MELD_E_LFO1_TYPE,          /* 0..5: Basic Shapes, Ramp, Wander,
                                 * Alternate, Euclid, Pulsate */
  LE_MELD_E_LFO1_SYNC,          /* 0/1: Free, Tempo */
  LE_MELD_E_LFO1_RETRIGGER,     /* 0/1 */
  LE_MELD_E_LFO1_RATE,          /* Hz, 0.01..200 */
  LE_MELD_E_LFO1_SYNCED_RATE,   /* 0..21: 8 bars .. 1/64 */
  LE_MELD_E_LFO1_PHASE,         /* degrees, 0..360 */
  LE_MELD_E_LFO1_MACRO1,        /* 0..1 */
  LE_MELD_E_LFO1_MACRO2,        /* 0..1 */
  LE_MELD_E_LFO1_FX1_TYPE,      /* 0..18: None .. Scrambler */
  LE_MELD_E_LFO1_FX1_MACRO,     /* 0..1 */
  LE_MELD_E_LFO1_FX2_TYPE,      /* 0..18 */
  LE_MELD_E_LFO1_FX2_MACRO,     /* 0..1 */
  LE_MELD_E_LFO2_WAVE,          /* 0..5: Sine, Triangle, Saw Up, Saw Down,
                                 * Rectangle, Random */
  LE_MELD_E_LFO2_SYNC,          /* 0/1 */
  LE_MELD_E_LFO2_RETRIGGER,     /* 0/1 */
  LE_MELD_E_LFO2_RATE,          /* Hz, 0.01..200 */
  LE_MELD_E_LFO2_SYNCED_RATE,   /* 0..21 */
  LE_MELD_E_LFO2_PHASE,         /* degrees, 0..360 */
  LE_MELD_E_AMP_ATTACK,         /* seconds, 0..40 */
  LE_MELD_E_AMP_DECAY,          /* seconds, 0.0015..40 */
  LE_MELD_E_AMP_RELEASE,        /* seconds, 0.0015..40 */
  LE_MELD_E_AMP_ATTACK_SLOPE,   /* -1..1 */
  LE_MELD_E_AMP_DECAY_SLOPE,    /* -1..1 */
  LE_MELD_E_AMP_RELEASE_SLOPE,  /* -1..1 */
  LE_MELD_E_AMP_SUSTAIN,        /* 0..1 */
  LE_MELD_E_AMP_LOOP,           /* 0..3: None, Trigger, Loop, AD Loop */
  LE_MELD_E_MOD_ATTACK,         /* seconds, 0..40 */
  LE_MELD_E_MOD_DECAY,          /* seconds, 0.0015..40 */
  LE_MELD_E_MOD_RELEASE,        /* seconds, 0.0015..40 */
  LE_MELD_E_MOD_INITIAL,        /* 0..1 */
  LE_MELD_E_MOD_PEAK,           /* 0..1 */
  LE_MELD_E_MOD_SUSTAIN,        /* 0..1 */
  LE_MELD_E_MOD_FINAL,          /* 0..1 */
  LE_MELD_E_MOD_ATTACK_SLOPE,   /* -1..1 */
  LE_MELD_E_MOD_DECAY_SLOPE,    /* -1..1 */
  LE_MELD_E_MOD_RELEASE_SLOPE,  /* -1..1 */
  LE_MELD_E_MOD_LOOP,           /* 0..3 */
  LE_MELD_E_TONE,               /* -1..1: low-pass below 0, high-pass above */
  LE_MELD_E_PAN,                /* -1..1 */
  LE_MELD_E_VOLUME,             /* dB, -50..24 */
  LE_MELD_E_GLIDE_MODE,         /* 0/1: Portamento, Glissando */
  LE_MELD_E_GLIDE_TIME,         /* seconds, 0..20 */
  LE_MELD_ENGINE_FIELDS
};

/* Engine `e` (0: A, 1: B), field `field`. */
#define LE_MELD_ENGINE(e, field) ((e) * LE_MELD_ENGINE_FIELDS + (field))

/* The modulation matrix: per engine, 25 targets (Detune, Pitch Mod, Pitch
 * Quant, Osc Macro 1, 2, Filter Freq, Filter Macro 1, 2, LFO 1 Rate, LFO 1
 * Macro 1, 2, LFO 1 FX 1, 2 Macro, LFO 2 Rate, Amp Attack, Decay, Release,
 * Sustain, Mod Attack, Decay, Release, Sustain, Tone, Pan, Volume), each with
 * an amount -1..1 from each of 19 sources (engine A's Amp Env, Mod Env, LFO 1,
 * LFO 1 FX, LFO 2, the same of engine B, Velocity, Note, Pitch Bend, Note PB,
 * Pressure, Slide, Mod Wheel, Random, Spread). */
#define LE_MELD_MOD_TARGETS 25
#define LE_MELD_MOD_SOURCES 19

typedef enum le_meld_param {
  LE_MELD_DRIVE = 2 * LE_MELD_ENGINE_FIELDS, /* 0..1 */
  LE_MELD_LIMITER,              /* 0/1 */
  LE_MELD_LINK_ENVELOPES,       /* 0/1: engine B's envelopes follow A's */
  LE_MELD_LEGACY_LOOP,          /* 0/1: a looping Mod envelope releases */
  LE_MELD_USE_SCALE,            /* 0/1, stored: Segno sends no scale */
  LE_MELD_SPREAD,               /* 0..1: the Spread source's depth */
  LE_MELD_ENGINE_B_DELAY,       /* seconds, 0..10 */
  LE_MELD_MONO_POLY,            /* 0: Mono, 1: Poly */
  LE_MELD_POLY_VOICES,          /* 0..6: 2, 3, 4, 5, 6, 8, 12 */
  LE_MELD_UNISON,               /* 0..2: 1..3 copies per note */
  LE_MELD_MONO_LEGATO,          /* 0/1 */
  LE_MELD_VOLUME,               /* linear, 0..1.995 */
  LE_MELD_MOD,                  /* the matrix: LE_MELD_MOD_AMOUNT */
  LE_MELD_PARAMS = LE_MELD_MOD + 2 * LE_MELD_MOD_TARGETS * LE_MELD_MOD_SOURCES
} le_meld_param;

/* The amount from `source` to engine `e`'s `target`. */
#define LE_MELD_MOD_AMOUNT(e, target, source) \
  (LE_MELD_MOD + ((e) * LE_MELD_MOD_TARGETS + (target)) * LE_MELD_MOD_SOURCES + (source))

/* Analog (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md,
 * "Analog: behavior"): two chains, each an oscillator, a filter with drive,
 * an amplifier, an LFO and a filter and an amp envelope, plus noise, glide,
 * vibrato and unison, in the values its presets store: knob positions 0..1
 * (bipolar amounts -1..1), switches 0/1 and enum indices in Live's order.
 * The parameters are the device's own, then two chain blocks
 * (LE_ANALOG_CHAIN). */

enum {
  LE_ANALOG_ENV_EXP = 0,      /* 0/1: exponential segments */
  LE_ANALOG_ENV_LOOP,         /* 0..3 */
  LE_ANALOG_ENV_FREE_RUN,     /* 0/1 */
  LE_ANALOG_ENV_LEGATO,       /* 0/1 */
  LE_ANALOG_ENV_ATTACK_VEL,   /* 0..1: velocity shortens the attack */
  LE_ANALOG_ENV_ATTACK,       /* 0..1: 5 ms .. 15 s */
  LE_ANALOG_ENV_DECAY,
  LE_ANALOG_ENV_VEL,          /* 0..1: velocity scales the levels */
  LE_ANALOG_ENV_SUSTAIN,      /* 0..1 */
  LE_ANALOG_ENV_SUSTAIN_TIME, /* 0..1: 0.1 s .. held */
  LE_ANALOG_ENV_RELEASE,
  LE_ANALOG_ENV_FIELDS
};

/* One chain's fields. */
enum {
  LE_ANALOG_OSC_ON = 0,         /* 0/1 */
  LE_ANALOG_OSC_SHAPE,          /* 0..3: Sine, Saw, Rectangle, Noise */
  LE_ANALOG_OSC_OCT,            /* -3..3 */
  LE_ANALOG_OSC_SEMI,           /* -12..12 */
  LE_ANALOG_OSC_MODE,           /* 0: Sub, 1: Sync */
  LE_ANALOG_OSC_ENV_TIME,       /* 0..1: the pitch envelope's time */
  LE_ANALOG_OSC_DETUNE,         /* 0..1, 0.5 in tune */
  LE_ANALOG_OSC_MOD1,           /* 0..1: pitch tracking, 0.5 = 1 */
  LE_ANALOG_OSC_PW,             /* 0..1 */
  LE_ANALOG_OSC_SUB,            /* 0..1: sub level or sync ratio */
  LE_ANALOG_OSC_BALANCE,        /* 0..1: filter 2 .. filter 1 */
  LE_ANALOG_OSC_ENV_AMOUNT,     /* -1..1: the pitch envelope's depth */
  LE_ANALOG_OSC_LFO_PITCH,      /* -1..1 */
  LE_ANALOG_OSC_LFO_PW,         /* -1..1 */
  LE_ANALOG_OSC_LEVEL,          /* 0..1 */
  LE_ANALOG_FILTER_ON,          /* 0/1 */
  LE_ANALOG_FILTER_TYPE,        /* 0..9: LP12, LP24, BP6, BP12, Notch2, Notch4,
                                 * HP12, HP24, Formant6, Formant12 */
  LE_ANALOG_FILTER_DRIVE,       /* 0..6: Off, Sym 1..3, Asym 1..3 */
  LE_ANALOG_FILTER_KEY_CUTOFF,  /* -1..1 */
  LE_ANALOG_FILTER_CUTOFF,      /* 0..1: 30 Hz .. 22 kHz */
  LE_ANALOG_FILTER_KEY_Q,       /* -1..1 */
  LE_ANALOG_FILTER_Q,           /* 0..1: Q 0.1 .. 120 */
  LE_ANALOG_FILTER_LFO_CUTOFF,  /* -1..1 */
  LE_ANALOG_FILTER_ENV_CUTOFF,  /* -1..1 */
  LE_ANALOG_FILTER_LFO_Q,       /* -1..1 */
  LE_ANALOG_FILTER_ENV_Q,       /* -1..1 */
  LE_ANALOG_AMP_ON,             /* 0/1 */
  LE_ANALOG_AMP_KEY_VOL,        /* -1..1 */
  LE_ANALOG_AMP_LEVEL,          /* 0..1 */
  LE_ANALOG_AMP_KEY_PAN,        /* -1..1 */
  LE_ANALOG_AMP_PAN,            /* 0..1, 0.5 centre */
  LE_ANALOG_AMP_LFO_VOL,        /* -1..1 */
  LE_ANALOG_AMP_LFO_PAN,        /* -1..1 */
  LE_ANALOG_AMP_ENV_PAN,        /* -1..1 */
  LE_ANALOG_LFO_ON,             /* 0/1 */
  LE_ANALOG_LFO_WAVE,           /* 0..4: Sine, Triangle, Rectangle, S&H, Noise */
  LE_ANALOG_LFO_SYNC,           /* 0..23: tempo division */
  LE_ANALOG_LFO_SYNC_ON,        /* 0/1 */
  LE_ANALOG_LFO_GATE_RESET,     /* 0/1: each note restarts it */
  LE_ANALOG_LFO_PW,             /* 0..1 */
  LE_ANALOG_LFO_SPEED,          /* 0..1: 0.05 .. 16.7 Hz */
  LE_ANALOG_LFO_PHASE,          /* 0..1 */
  LE_ANALOG_LFO_DELAY,          /* 0..1 */
  LE_ANALOG_LFO_FADE,           /* 0..1 */
  LE_ANALOG_FILTER_ENV,         /* LE_ANALOG_ENV_FIELDS fields */
  LE_ANALOG_AMP_ENV = LE_ANALOG_FILTER_ENV + LE_ANALOG_ENV_FIELDS,
  LE_ANALOG_CHAIN_LINK = LE_ANALOG_AMP_ENV + LE_ANALOG_ENV_FIELDS,
                                /* chain 1: filter 1 into filter 2, 0..1;
                                 * chain 2: filter 2 follows filter 1, 0/1 */
  LE_ANALOG_CHAIN_FIELDS
};

typedef enum le_analog_param {
  LE_ANALOG_POLYPHONY = 0,      /* 0..9: Mono, 2, 4, 8, 12 .. 32 */
  LE_ANALOG_BEND_RANGE,         /* octaves, 0..1 */
  LE_ANALOG_VOLUME,             /* 0..1 */
  LE_ANALOG_NOTE_BEND_RANGE,    /* semitones, 0..48 (MPE, stored) */
  LE_ANALOG_PRESSURE_TARGET1,   /* 0..46 (stored) */
  LE_ANALOG_PRESSURE_AMOUNT1,
  LE_ANALOG_PRESSURE_TARGET2,
  LE_ANALOG_PRESSURE_AMOUNT2,
  LE_ANALOG_SLIDE_TARGET1,
  LE_ANALOG_SLIDE_AMOUNT1,
  LE_ANALOG_SLIDE_TARGET2,
  LE_ANALOG_SLIDE_AMOUNT2,
  LE_ANALOG_OCTAVE,             /* -3..3 */
  LE_ANALOG_TRANSPOSE,          /* -12..12 */
  LE_ANALOG_FINE_TUNE,          /* 0..1, 0.5 in tune */
  LE_ANALOG_UNISON_ON,          /* 0/1 */
  LE_ANALOG_UNISON,             /* 0: 2 voices, 1: 4 */
  LE_ANALOG_UNISON_DETUNE,      /* 0..1 */
  LE_ANALOG_UNISON_DELAY,       /* 0..1 */
  LE_ANALOG_PRIORITY,           /* 0..2: High, Low, Last */
  LE_ANALOG_STRETCH,            /* 0..1 (stored) */
  LE_ANALOG_ERROR,              /* 0..1 (stored) */
  LE_ANALOG_VIBRATO_ON,         /* 0/1 */
  LE_ANALOG_VIBRATO_SPEED,      /* 0..1 */
  LE_ANALOG_VIBRATO_FADE,
  LE_ANALOG_VIBRATO_AMOUNT,
  LE_ANALOG_VIBRATO_ERROR,
  LE_ANALOG_VIBRATO_DELAY,
  LE_ANALOG_VIBRATO_WHEEL,
  LE_ANALOG_GLIDE_ON,           /* 0/1 */
  LE_ANALOG_GLIDE_TIME,         /* 0..1 */
  LE_ANALOG_GLIDE_MODE,         /* 0: Prop, 1: Const */
  LE_ANALOG_GLIDE_LEGATO,       /* 0/1 */
  LE_ANALOG_NOISE_ON,           /* 0/1 */
  LE_ANALOG_NOISE_COLOR,        /* 0..1: 20 Hz .. 22 kHz */
  LE_ANALOG_NOISE_BALANCE,      /* 0..1: filter 2 .. filter 1 */
  LE_ANALOG_NOISE_LEVEL,        /* 0..1 */
  LE_ANALOG_CHAINS,             /* two LE_ANALOG_CHAIN_FIELDS blocks */
  LE_ANALOG_PARAMS = LE_ANALOG_CHAINS + 2 * LE_ANALOG_CHAIN_FIELDS
} le_analog_param;

/* Chain `c` (0, 1), field `field`. */
#define LE_ANALOG_CHAIN(c, field) (LE_ANALOG_CHAINS + (c) * LE_ANALOG_CHAIN_FIELDS + (field))

/* Electric (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md,
 * "Electric: behavior"): a mallet strikes a fork of four resonators (the
 * tone bar, two tine partials and a fixed-pitch "mallet noise"), a damper
 * thumps it at note-on and note-off, and a pickup turns it into the output,
 * in the values its presets store: knob positions 0..1, Semitone 0..24
 * (12 in tune), Voices 0..30 and the pickup model 0/1, in the presets'
 * order. */

typedef enum le_electric_param {
  LE_ELECTRIC_VOICES = 0,            /* 0..30: 2..32 voices */
  LE_ELECTRIC_BEND_RANGE,            /* octaves, 0..1 */
  LE_ELECTRIC_NOTE_BEND_RANGE,       /* semitones, 0..48 (MPE, stored) */
  LE_ELECTRIC_VOLUME,                /* 0..1 */
  LE_ELECTRIC_SEMITONE,              /* 0..24, 12 in tune */
  LE_ELECTRIC_DETUNE,                /* 0..1, 0.5 in tune: +-50 cents */
  LE_ELECTRIC_STRETCH,               /* 0..1 */
  LE_ELECTRIC_MALLET_STIFFNESS,      /* 0..1: 10 Hz .. 7.6 kHz */
  LE_ELECTRIC_STIFFNESS_KEY,         /* 0..1 */
  LE_ELECTRIC_STIFFNESS_VEL,         /* 0..1 */
  LE_ELECTRIC_MALLET_FORCE,          /* 0..1 */
  LE_ELECTRIC_FORCE_KEY,             /* 0..1 */
  LE_ELECTRIC_FORCE_VEL,             /* 0..1 */
  LE_ELECTRIC_NOISE_PITCH,           /* 0..1 */
  LE_ELECTRIC_NOISE_DECAY,           /* 0..1 */
  LE_ELECTRIC_NOISE_AMOUNT,          /* 0..1 */
  LE_ELECTRIC_NOISE_KEY,             /* 0..1 */
  LE_ELECTRIC_RELEASE,               /* 0..1: the fork's release time */
  LE_ELECTRIC_TINE_DECAY,            /* 0..1 */
  LE_ELECTRIC_TINE_VOLUME,           /* 0..1 */
  LE_ELECTRIC_TINE_KEY,              /* 0..1 */
  LE_ELECTRIC_TINE_COLOR,            /* 0..1 */
  LE_ELECTRIC_TONE_DECAY,            /* 0..1 */
  LE_ELECTRIC_TONE_VOLUME,           /* 0..1 */
  LE_ELECTRIC_PICKUP_SYMMETRY,       /* 0..1 */
  LE_ELECTRIC_PICKUP_DISTANCE,       /* 0..1 */
  LE_ELECTRIC_PICKUP_MODEL,          /* 0: R (electromagnetic), 1: W */
  LE_ELECTRIC_PICKUP_IN,             /* 0..1 */
  LE_ELECTRIC_PICKUP_OUT,            /* 0..1 */
  LE_ELECTRIC_PICKUP_KEY,            /* 0..1 */
  LE_ELECTRIC_DAMPER_TONE,           /* 0..1 */
  LE_ELECTRIC_DAMPER_AMOUNT,         /* 0..1 */
  LE_ELECTRIC_DAMPER_BALANCE,        /* 0..1: note-on .. note-off */
  LE_ELECTRIC_PARAMS
} le_electric_param;

/* Tension (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md,
 * "Tension: behavior"): a physically modelled string, struck, plucked or
 * bowed, with a damper, a finger on a fret, a pickup, Analog's filter with
 * its envelope and LFO, and a body, in the values its presets store: knob
 * positions 0..1, key and velocity amounts -1..1, switches 0/1 and enum
 * indices, in the presets' order. */

typedef enum le_tension_param {
  LE_TENSION_POLYPHONY = 0,          /* 0..9: Mono, 2, 4, 8, 12 .. 32 */
  LE_TENSION_BEND_RANGE,             /* semitones, 0..12 */
  LE_TENSION_OCTAVE,                 /* -3..3 */
  LE_TENSION_TRANSPOSE,              /* -12..12 */
  LE_TENSION_FINE_TUNE,              /* 0..1, 0.5 in tune */
  LE_TENSION_PRIORITY,               /* 0..2: High, Low, Last */
  LE_TENSION_UNISON_ON,              /* 0/1 */
  LE_TENSION_UNISON,                 /* 0: 2 voices, 1: 4 */
  LE_TENSION_UNISON_DETUNE,          /* 0..1 */
  LE_TENSION_UNISON_DELAY,           /* 0..1 */
  LE_TENSION_STRETCH,                /* 0..1: the key 0.992..1.008 times about A4 */
  LE_TENSION_ERROR,                  /* 0..1: a random rise up to 0.02 octave */
  LE_TENSION_VIBRATO_ON,             /* 0/1 */
  LE_TENSION_VIBRATO_SPEED,          /* 0..1 */
  LE_TENSION_VIBRATO_FADE,
  LE_TENSION_VIBRATO_AMOUNT,
  LE_TENSION_VIBRATO_ERROR,
  LE_TENSION_VIBRATO_DELAY,
  LE_TENSION_VIBRATO_WHEEL,
  LE_TENSION_GLIDE_ON,               /* 0/1 */
  LE_TENSION_GLIDE_TIME,             /* 0..1 */
  LE_TENSION_GLIDE_PROP,             /* 0/1 */
  LE_TENSION_GLIDE_LEGATO,           /* 0/1 */
  LE_TENSION_EXC_POS,                /* 0..1: 5 % .. 50 % of the string */
  LE_TENSION_EXC_POS_ABS,            /* 0/1 */
  LE_TENSION_EXC_POS_KEY,            /* -1..1 */
  LE_TENSION_EXC_POS_VEL,            /* -1..1 */
  LE_TENSION_DAMPER_POS,             /* 0..1 */
  LE_TENSION_DAMPER_POS_ABS,         /* 0/1 */
  LE_TENSION_DAMPER_POS_KEY,         /* -1..1 */
  LE_TENSION_DAMPER_POS_VEL,         /* -1..1 */
  LE_TENSION_EXC_ON,                 /* 0/1 */
  LE_TENSION_EXC_TYPE,               /* 0..3: Bow, Hammer, Bouncing Hammer, Plectrum */
  LE_TENSION_EXC_X,                  /* 0..1: force, mass or protrusion */
  LE_TENSION_EXC_X_KEY,              /* -1..1 */
  LE_TENSION_EXC_X_VEL,              /* -1..1 */
  LE_TENSION_EXC_STIFF,              /* 0..1: friction or stiffness */
  LE_TENSION_EXC_STIFF_KEY,
  LE_TENSION_EXC_STIFF_VEL,
  LE_TENSION_EXC_VEL,                /* 0..1: the exciter's velocity */
  LE_TENSION_EXC_VEL_KEY,
  LE_TENSION_EXC_VEL_VEL,
  LE_TENSION_EXC_DAMPING,            /* 0..1 */
  LE_TENSION_PICKUP_ON,              /* 0/1 */
  LE_TENSION_PICKUP_POS,             /* 0..1 */
  LE_TENSION_DAMPER_ON,              /* 0/1 */
  LE_TENSION_DAMPER_MASS,            /* 0..1 */
  LE_TENSION_DAMPER_MASS_KEY,        /* -1..1 */
  LE_TENSION_DAMPER_STIFF,
  LE_TENSION_DAMPER_STIFF_KEY,
  LE_TENSION_DAMPER_VEL,
  LE_TENSION_DAMPER_VEL_KEY,
  LE_TENSION_DAMPER_DAMPING,
  LE_TENSION_DAMPER_GATED,           /* 0/1 */
  LE_TENSION_STRING_DAMPING,         /* 0..1 */
  LE_TENSION_STRING_DAMPING_KEY,     /* -1..1 */
  LE_TENSION_STRING_DECAY,           /* 0..1 */
  LE_TENSION_STRING_DECAY_KEY,       /* -1..1 */
  LE_TENSION_STRING_RATIO,           /* 0..1: the release's decay ratio */
  LE_TENSION_STRING_INHARM,          /* 0..1 */
  LE_TENSION_TERM_ON,                /* 0/1 */
  LE_TENSION_TERM_FINGER_STIFF,      /* 0..1 */
  LE_TENSION_TERM_FINGER_FORCE,      /* 0..1 */
  LE_TENSION_TERM_FINGER_FORCE_KEY,  /* -1..1 */
  LE_TENSION_TERM_FINGER_FORCE_VEL,  /* -1..1 */
  LE_TENSION_TERM_FRET_STIFF,        /* 0..1 */
  LE_TENSION_LFO_ON,                 /* 0/1 */
  LE_TENSION_LFO_WAVE,               /* 0..4 */
  LE_TENSION_LFO_SYNC,               /* 0..23 */
  LE_TENSION_LFO_SYNC_ON,            /* 0/1 */
  LE_TENSION_LFO_DELAY,              /* 0..1 */
  LE_TENSION_LFO_SPEED,              /* 0..1 */
  LE_TENSION_LFO_FADE,               /* 0..1 */
  LE_TENSION_FILTER_ON,              /* 0/1 */
  LE_TENSION_FILTER_TYPE,            /* 0..9, as Analog's */
  LE_TENSION_FILTER_CUTOFF,          /* 0..1 */
  LE_TENSION_FILTER_KEY_CUTOFF,      /* -1..1 */
  LE_TENSION_FILTER_LFO_CUTOFF,      /* -1..1 */
  LE_TENSION_FILTER_ENV_CUTOFF,      /* -1..1 */
  LE_TENSION_FILTER_Q,               /* 0..1 */
  LE_TENSION_FILTER_KEY_Q,           /* -1..1 */
  LE_TENSION_FILTER_LFO_Q,           /* -1..1 */
  LE_TENSION_FILTER_ENV_Q,           /* -1..1 */
  LE_TENSION_FENV_ON,                /* 0/1 */
  LE_TENSION_FENV_ATTACK,            /* 0..1 */
  LE_TENSION_FENV_DECAY,
  LE_TENSION_FENV_SUSTAIN,
  LE_TENSION_FENV_RELEASE,
  LE_TENSION_FENV_ATTACK_VEL,
  LE_TENSION_FENV_VEL,
  LE_TENSION_BODY_ON,                /* 0/1 */
  LE_TENSION_BODY_TYPE,              /* 0..3 */
  LE_TENSION_BODY_SIZE,              /* 0..4 */
  LE_TENSION_BODY_DECAY,             /* 0..1 */
  LE_TENSION_BODY_LOW_CUT,           /* 0..1 */
  LE_TENSION_BODY_HIGH_CUT,          /* 0..1 */
  LE_TENSION_BODY_LEVEL,             /* 0..1: the device's volume */
  LE_TENSION_BODY_MIX,               /* 0..1: string .. body */
  LE_TENSION_NOTE_BEND_RANGE,        /* semitones, 0..48 (MPE, stored) */
  LE_TENSION_PRESSURE_TARGET1,       /* (stored) */
  LE_TENSION_PRESSURE_AMOUNT1,
  LE_TENSION_PRESSURE_TARGET2,
  LE_TENSION_PRESSURE_AMOUNT2,
  LE_TENSION_SLIDE_TARGET1,
  LE_TENSION_SLIDE_AMOUNT1,
  LE_TENSION_SLIDE_TARGET2,
  LE_TENSION_SLIDE_AMOUNT2,
  LE_TENSION_PARAMS
} le_tension_param;

/* Collision (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md,
 * "Collision: behavior"): a mallet and a noise source strike two
 * resonators (beam, marimba, string, membrane, plate, pipe, tube), with two
 * LFOs and a modulation matrix, in the values its presets store, each in
 * its own unit (semitones, cents, degrees, -5..5 amounts), in the presets'
 * order: the exciters, two resonator blocks (LE_COLLISION_RES), the
 * structure, two LFO blocks (LE_COLLISION_LFO), then the device's own. */

/* One resonator's fields. */
enum {
  LE_COLLISION_R_ON = 0,             /* 0/1 */
  LE_COLLISION_R_TYPE,               /* 0..6: Beam, Marimba, String, Membrane, Plate, Pipe, Tube */
  LE_COLLISION_R_QUALITY,            /* 0..3: 4, 16, 30, 70 modes */
  LE_COLLISION_R_TUNE,               /* -48..48 semitones */
  LE_COLLISION_R_FINE,               /* -50..50 cents */
  LE_COLLISION_R_TUNE_KEY,           /* -2..2 */
  LE_COLLISION_R_PITCH_ENV,          /* -1..1 octaves */
  LE_COLLISION_R_PITCH_ENV_VEL,      /* -5..5 */
  LE_COLLISION_R_PITCH_ENV_TIME,     /* 0..1 */
  LE_COLLISION_R_DECAY,              /* 0..1 */
  LE_COLLISION_R_DECAY_VEL,          /* -5..5 */
  LE_COLLISION_R_DECAY_KEY,          /* -2..2 */
  LE_COLLISION_R_OFF_DECAY,          /* 0..1 */
  LE_COLLISION_R_MATERIAL,           /* -1..1 */
  LE_COLLISION_R_MATERIAL_VEL,       /* -5..5 */
  LE_COLLISION_R_MATERIAL_KEY,       /* -2..2 */
  LE_COLLISION_R_RADIUS,             /* 0..1 */
  LE_COLLISION_R_RADIUS_VEL,         /* -5..5 */
  LE_COLLISION_R_RADIUS_KEY,         /* -2..2 */
  LE_COLLISION_R_RATIO,              /* 0..1 */
  LE_COLLISION_R_BRIGHTNESS,         /* -1..1 */
  LE_COLLISION_R_BLEED,              /* 0..1 */
  LE_COLLISION_R_INHARMONICS,        /* -1..1 */
  LE_COLLISION_R_INHARMONICS_VEL,    /* -5..5 */
  LE_COLLISION_R_OPENING,            /* 0..1 */
  LE_COLLISION_R_OPENING_VEL,        /* -5..5 */
  LE_COLLISION_R_HIT,                /* 0..1 */
  LE_COLLISION_R_HIT_RANDOM,         /* 0..1 */
  LE_COLLISION_R_LISTEN_L,           /* 0..1 */
  LE_COLLISION_R_LISTEN_R,           /* 0..1 */
  LE_COLLISION_R_PAN,                /* -1..1 */
  LE_COLLISION_R_PAN_KEY,            /* -1..1 */
  LE_COLLISION_R_VOLUME,             /* 0..1 */
  LE_COLLISION_R_FIELDS
};

/* One LFO's fields. */
enum {
  LE_COLLISION_L_ON = 0,             /* 0/1 */
  LE_COLLISION_L_SHAPE,              /* 0..6: Sine, Square, Triangle, Ramp Up, Ramp Down, S&H, Random */
  LE_COLLISION_L_RETRIGGER,          /* 0/1 */
  LE_COLLISION_L_SYNC,               /* 0/1 */
  LE_COLLISION_L_RATE,               /* 0..1: 0.01 .. 10 Hz */
  LE_COLLISION_L_SYNC_RATE,          /* 0..21 */
  LE_COLLISION_L_RATE_KEY,           /* -2..2 */
  LE_COLLISION_L_PHASE,              /* 0..360 degrees */
  LE_COLLISION_L_DEPTH,              /* 0..1 */
  LE_COLLISION_L_DEPTH_VEL,          /* -5..5 */
  LE_COLLISION_L_TARGET1,            /* 0..16 */
  LE_COLLISION_L_AMOUNT1,            /* -5..5 */
  LE_COLLISION_L_TARGET2,
  LE_COLLISION_L_AMOUNT2,
  LE_COLLISION_L_FIELDS
};

typedef enum le_collision_param {
  LE_COLLISION_MALLET_ON = 0,        /* 0/1 */
  LE_COLLISION_MALLET_VOLUME,        /* 0..1 */
  LE_COLLISION_MALLET_VOLUME_VEL,    /* -5..5 */
  LE_COLLISION_MALLET_VOLUME_KEY,    /* -2..2 */
  LE_COLLISION_MALLET_STIFFNESS,     /* 0..1 */
  LE_COLLISION_MALLET_STIFFNESS_VEL, /* -5..5 */
  LE_COLLISION_MALLET_STIFFNESS_KEY, /* -2..2 */
  LE_COLLISION_MALLET_NOISE,         /* 0..1 */
  LE_COLLISION_MALLET_NOISE_VEL,     /* -5..5 */
  LE_COLLISION_MALLET_NOISE_KEY,     /* -2..2 */
  LE_COLLISION_MALLET_NOISE_COLOR,   /* 0..1 */
  LE_COLLISION_NOISE_ON,             /* 0/1 */
  LE_COLLISION_NOISE_VOLUME,         /* 0..1 */
  LE_COLLISION_NOISE_VOLUME_VEL,     /* -5..5 */
  LE_COLLISION_NOISE_VOLUME_KEY,     /* -2..2 */
  LE_COLLISION_NOISE_FILTER,         /* 0..3: LP, HP, BP, LP+HP */
  LE_COLLISION_NOISE_FREQ,           /* 0..1 */
  LE_COLLISION_NOISE_FREQ_VEL,       /* -8..8 */
  LE_COLLISION_NOISE_FREQ_KEY,       /* -2..2 */
  LE_COLLISION_NOISE_FREQ_ENV,       /* -5..5 */
  LE_COLLISION_NOISE_Q,              /* 0..1 */
  LE_COLLISION_NOISE_ATTACK,         /* 0..1 */
  LE_COLLISION_NOISE_DECAY,          /* 0..1 */
  LE_COLLISION_NOISE_SUSTAIN,        /* 0..1 */
  LE_COLLISION_NOISE_RELEASE,        /* 0..1 */
  LE_COLLISION_RES1,                 /* two LE_COLLISION_R_FIELDS blocks */
  LE_COLLISION_STRUCTURE = LE_COLLISION_RES1 + 2 * LE_COLLISION_R_FIELDS, /* 0: 1 > 2, 1: 1 + 2 */
  LE_COLLISION_LFO1,                 /* two LE_COLLISION_L_FIELDS blocks */
  LE_COLLISION_BEND_RANGE = LE_COLLISION_LFO1 + 2 * LE_COLLISION_L_FIELDS, /* 0..24 semitones */
  LE_COLLISION_BEND_TARGET,          /* 0..17 */
  LE_COLLISION_BEND_AMOUNT,          /* -5..5 */
  LE_COLLISION_WHEEL_TARGET1,
  LE_COLLISION_WHEEL_AMOUNT1,
  LE_COLLISION_WHEEL_TARGET2,
  LE_COLLISION_WHEEL_AMOUNT2,
  LE_COLLISION_PRESSURE_TARGET1,
  LE_COLLISION_PRESSURE_AMOUNT1,
  LE_COLLISION_PRESSURE_TARGET2,
  LE_COLLISION_PRESSURE_AMOUNT2,
  LE_COLLISION_POLYPHONY,            /* 0..8: 2p voices (0: mono) */
  LE_COLLISION_RETRIGGER,            /* 0/1 */
  LE_COLLISION_VOLUME,               /* 0..1 */
  LE_COLLISION_NOTE_BEND_RANGE,      /* 0..48 semitones (MPE, stored) */
  LE_COLLISION_SLIDE_TARGET1,        /* (stored) */
  LE_COLLISION_SLIDE_AMOUNT1,
  LE_COLLISION_SLIDE_TARGET2,
  LE_COLLISION_SLIDE_AMOUNT2,
  LE_COLLISION_PARAMS
} le_collision_param;

/* Resonator `r` (0, 1), field `field`; LFO `l` (0, 1), field `field`. */
#define LE_COLLISION_RES(r, field) (LE_COLLISION_RES1 + (r) * LE_COLLISION_R_FIELDS + (field))
#define LE_COLLISION_LFO(l, field) (LE_COLLISION_LFO1 + (l) * LE_COLLISION_L_FIELDS + (field))

/* Wavetable (docs/brainstorm/2026-11-24-ableton-devices-brainstorm-doc.md,
 * "Wavetable: behavior"): two wavetable oscillators, each with an effect
 * (FM, Classic or Modern) and unison, a sub oscillator, two filters, three
 * envelopes, two LFOs and a matrix of 13 sources into 52 targets. The
 * oscillators' wavetables are set apart (le_engine_set_instrument_wavetable).
 * Values are in the units Live's presets store. */
/* A wavetable frame's samples, and the most frames a wavetable holds
 * (le_engine_set_instrument_wavetable). */
#define LE_WAVETABLE_FRAME 1024
#define LE_WAVETABLE_FRAMES_MAX 256
#define LE_WT_OSC_FIELDS 9
#define LE_WT_FILTER_FIELDS 9
#define LE_WT_AMP_FIELDS 8
#define LE_WT_ENV_FIELDS 11
#define LE_WT_LFO_FIELDS 9
#define LE_WT_MOD_SOURCES 13
#define LE_WT_MOD_TARGETS 52

/* An oscillator's fields, from LE_WT_OSC1 or LE_WT_OSC2. */
enum {
  LE_WT_OSC_ON = 0,       /* 0/1 */
  LE_WT_OSC_TRANSPOSE,    /* semitones, -24..24 */
  LE_WT_OSC_DETUNE,       /* semitones, -0.5..0.5 */
  LE_WT_OSC_POSITION,     /* 0..1 */
  LE_WT_OSC_EFFECT_MODE,  /* 0 None, 1 FM, 2 Classic, 3 Modern */
  LE_WT_OSC_EFFECT1,      /* -1..1 */
  LE_WT_OSC_EFFECT2,      /* 0..1 */
  LE_WT_OSC_PAN,          /* -1..1 */
  LE_WT_OSC_GAIN          /* 0..1 */
};

/* A filter's fields, from LE_WT_FILTER1 or LE_WT_FILTER2. */
enum {
  LE_WT_FILTER_ON = 0,       /* 0/1 */
  LE_WT_FILTER_TYPE,         /* 0 Lowpass, 1 Highpass, 2 Bandpass, 3 Notch, 4 Morph */
  LE_WT_FILTER_CIRCUIT_LPHP, /* 0 Clean, 1 OSR, 2 MS2, 3 SMP, 4 PRD */
  LE_WT_FILTER_CIRCUIT_BPNOMO, /* 0 Clean, 1 OSR */
  LE_WT_FILTER_SLOPE,        /* 0: 12 dB, 1: 24 dB */
  LE_WT_FILTER_FREQUENCY,    /* Hz, 20..20480 */
  LE_WT_FILTER_RESONANCE,    /* 0..1.25 */
  LE_WT_FILTER_DRIVE,        /* dB, 0..24 */
  LE_WT_FILTER_MORPH         /* 0..1 */
};

/* An envelope's fields, from LE_WT_ENV2 or LE_WT_ENV3. The Amp envelope,
 * from LE_WT_AMP_ENV, has the first six, then its sustain and loop mode
 * (LE_WT_AMP_SUSTAIN, LE_WT_AMP_LOOP_MODE): it rises from 0 to 1 and falls
 * to 0. */
enum {
  LE_WT_ENV_ATTACK = 0,   /* seconds, 0..20 */
  LE_WT_ENV_DECAY,        /* seconds, 0.0015..20 */
  LE_WT_ENV_RELEASE,      /* seconds, 0.0015..20 */
  LE_WT_ENV_ATTACK_SLOPE, /* -1..1 */
  LE_WT_ENV_DECAY_SLOPE,  /* -1..1 */
  LE_WT_ENV_RELEASE_SLOPE, /* -1..1 */
  LE_WT_ENV_INITIAL,      /* 0..1 */
  LE_WT_ENV_PEAK,         /* 0..1 */
  LE_WT_ENV_SUSTAIN,      /* 0..1 */
  LE_WT_ENV_FINAL,        /* 0..1 */
  LE_WT_ENV_LOOP_MODE,    /* 0 None, 1 Trigger, 2 Loop */
  LE_WT_AMP_SUSTAIN = LE_WT_ENV_INITIAL,       /* 0..1 */
  LE_WT_AMP_LOOP_MODE = LE_WT_ENV_INITIAL + 1  /* 0 None, 1 Trigger, 2 Loop */
};

/* An LFO's fields, from LE_WT_LFO1 or LE_WT_LFO2. */
enum {
  LE_WT_LFO_RETRIGGER = 0, /* 0/1 */
  LE_WT_LFO_TYPE,          /* 0 Sine, 1 Triangle, 2 Saw, 3 Square, 4 Random */
  LE_WT_LFO_AMOUNT,        /* 0..1 */
  LE_WT_LFO_SHAPING,       /* -1..1 */
  LE_WT_LFO_PHASE_OFFSET,  /* degrees, 0..360 */
  LE_WT_LFO_SYNC,          /* 0 Hz, 1 tempo */
  LE_WT_LFO_RATE,          /* Hz, 0.01..30 */
  LE_WT_LFO_SYNCED_RATE,   /* 0..21 */
  LE_WT_LFO_ATTACK         /* seconds, 0..20 */
};

typedef enum le_wavetable_param {
  LE_WT_OSC1 = 0,
  LE_WT_OSC2 = LE_WT_OSC1 + LE_WT_OSC_FIELDS,
  LE_WT_SUB_ON = LE_WT_OSC2 + LE_WT_OSC_FIELDS, /* 0/1 */
  LE_WT_SUB_TONE,           /* 0..1 */
  LE_WT_SUB_GAIN,           /* 0..1 */
  LE_WT_SUB_TRANSPOSE,      /* octaves down, 0..2 */
  LE_WT_FILTER1,
  LE_WT_FILTER2 = LE_WT_FILTER1 + LE_WT_FILTER_FIELDS,
  LE_WT_AMP_ENV = LE_WT_FILTER2 + LE_WT_FILTER_FIELDS,
  LE_WT_ENV2 = LE_WT_AMP_ENV + LE_WT_AMP_FIELDS,
  LE_WT_ENV3 = LE_WT_ENV2 + LE_WT_ENV_FIELDS,
  LE_WT_LFO1 = LE_WT_ENV3 + LE_WT_ENV_FIELDS,
  LE_WT_LFO2 = LE_WT_LFO1 + LE_WT_LFO_FIELDS,
  LE_WT_TIME_SCALE = LE_WT_LFO2 + LE_WT_LFO_FIELDS, /* -1..1 */
  LE_WT_MOD_AMOUNT_ALL,     /* 0..2: the matrix's depth */
  LE_WT_UNISON_MODE,        /* 0 None, 1 Classic, 2 Shimmer, 3 Noise, 4 Phase Sync, 5 Position Spread, 6 Random Note */
  LE_WT_UNISON_VOICES,      /* 2..8 */
  LE_WT_UNISON_AMOUNT,      /* 0..1 */
  LE_WT_TRANSPOSE,          /* semitones, -48..48 */
  LE_WT_FILTER_ROUTING,     /* 0 Serial, 1 Parallel, 2 Split */
  LE_WT_GLIDE,              /* seconds, 0..20 */
  LE_WT_VOLUME,             /* 0..1 */
  LE_WT_MONO_POLY,          /* 0 Mono, 1 Poly */
  LE_WT_POLY_VOICES,        /* 0..6: 2, 3, 4, 5, 6, 7, 8 */
  LE_WT_HIGH_QUALITY,       /* 0/1 */
  LE_WT_MOD,                /* the matrix: LE_WT_MOD_INDEX */
  LE_WT_PARAMS = LE_WT_MOD + LE_WT_MOD_TARGETS * LE_WT_MOD_SOURCES
} le_wavetable_param;

/* The matrix amount of source `source` (0..12: Amp, Env 2, Env 3, LFO 1,
 * LFO 2, Velocity, Note, Pitch Bend, Pressure, Mod Wheel, Random, Note
 * Pitch Bend and Slide; the last two are MPE's, stored) into target
 * `target` (0..51, the order Live's presets list them in). */
#define LE_WT_MOD_INDEX(target, source) (LE_WT_MOD + (target) * LE_WT_MOD_SOURCES + (source))

/* The sample player (SEG-109): Simpler's Classic and One-Shot modes, also
 * playing Sampler's zones, unwarped. Its samples (zones) are set apart
 * (le_engine_begin_instrument_samples). Values are in the units Live's
 * presets store: times in ms, levels linear, the volume in dB, frequencies
 * in Hz, switches 0/1 and choices as their stored index. */

/* An envelope's fields, from LE_SMP_PITCH_ENV, LE_SMP_FILTER_ENV or
 * LE_SMP_AMP_ENV. The levels are -1..1 for the pitch envelope, 0..1 for the
 * filter's and 0.000316..1 for the amp's. */
enum {
  LE_SMP_ENV_ATTACK_TIME = 0, /* ms, 0.1..20000 */
  LE_SMP_ENV_ATTACK_LEVEL,
  LE_SMP_ENV_ATTACK_SLOPE,    /* -1..1 */
  LE_SMP_ENV_DECAY_TIME,      /* ms, 1..60000 */
  LE_SMP_ENV_DECAY_LEVEL,
  LE_SMP_ENV_DECAY_SLOPE,     /* -1..1 */
  LE_SMP_ENV_SUSTAIN_LEVEL,
  LE_SMP_ENV_RELEASE_TIME,    /* ms, 1..60000 */
  LE_SMP_ENV_RELEASE_LEVEL,
  LE_SMP_ENV_RELEASE_SLOPE,   /* -1..1 */
  LE_SMP_ENV_LOOP_MODE,       /* 0 None, 1 Loop, 2 Beat, 3 Sync, 4 Trigger */
  LE_SMP_ENV_LOOP_TIME,       /* ms, 0.2..20000 */
  LE_SMP_ENV_REPEAT_TIME,     /* 0..14 */
  LE_SMP_ENV_TIME_VEL,        /* %, -100..100 */
  LE_SMP_ENV_FIELDS
};

/* What a modulation connection drives (Sampler): its target. */
typedef enum le_sampler_mod_target {
  LE_SMP_TARGET_OFF = 0,
  LE_SMP_TARGET_SAMPLE_SELECTOR,
  LE_SMP_TARGET_SAMPLE_OFFSET,
  LE_SMP_TARGET_LOOP_START,
  LE_SMP_TARGET_LOOP_LENGTH,
  LE_SMP_TARGET_RELEASE_LOOP,
  LE_SMP_TARGET_PITCH,
  LE_SMP_TARGET_PITCH_SAMPLE,
  LE_SMP_TARGET_PITCH_OSC,
  LE_SMP_TARGET_PITCH_ENV_AMOUNT,
  LE_SMP_TARGET_OSC_VOLUME,
  LE_SMP_TARGET_SHAPER_AMOUNT,
  LE_SMP_TARGET_FILTER_FREQ,
  LE_SMP_TARGET_FILTER_Q, /* the older filters' Q, which the newer filters do not read */
  LE_SMP_TARGET_FILTER_RES,
  LE_SMP_TARGET_FILTER_MORPH,
  LE_SMP_TARGET_FILTER_DRIVE,
  LE_SMP_TARGET_FILTER_ENV_AMOUNT,
  LE_SMP_TARGET_VOLUME,
  LE_SMP_TARGET_PAN,
  LE_SMP_TARGET_TIME,
  LE_SMP_TARGET_LFO1_RATE,
  LE_SMP_TARGET_LFO1_VOLUME,
  LE_SMP_TARGET_LFO1_PAN,
  LE_SMP_TARGET_LFO1_FILTER,
  LE_SMP_TARGET_LFO1_PITCH,
  LE_SMP_TARGET_LFO2_RATE,
  LE_SMP_TARGET_LFO2_AMOUNT_A,
  LE_SMP_TARGET_LFO2_AMOUNT_B,
  LE_SMP_TARGET_LFO3_RATE,
  LE_SMP_TARGET_LFO3_AMOUNT_A,
  LE_SMP_TARGET_LFO3_AMOUNT_B,
  LE_SMP_MOD_TARGETS
} le_sampler_mod_target;

/* A modulation source's two connections, A and B: each an amount and the
 * target it drives. */
enum {
  LE_SMP_MOD_AMOUNT_A = 0, /* %, -100..100 */
  LE_SMP_MOD_TARGET_A,     /* le_sampler_mod_target */
  LE_SMP_MOD_AMOUNT_B,
  LE_SMP_MOD_TARGET_B,
  LE_SMP_MOD_FIELDS
};

/* LFO 2 and LFO 3 (Sampler): the settings of LE_SMP_LFO_TYPE..LE_SMP_LFO_WIDTH
 * in the same order, then the LFO's two connections. */
enum {
  LE_SMP_AUX_LFO_ON = 0,  /* 0/1 */
  LE_SMP_AUX_LFO_TYPE,    /* as LE_SMP_LFO_TYPE, and so on to WIDTH */
  LE_SMP_AUX_LFO_RATE,
  LE_SMP_AUX_LFO_RATE_TYPE,
  LE_SMP_AUX_LFO_BEAT_RATE,
  LE_SMP_AUX_LFO_STEREO_MODE,
  LE_SMP_AUX_LFO_SPIN,
  LE_SMP_AUX_LFO_PHASE,
  LE_SMP_AUX_LFO_OFFSET,
  LE_SMP_AUX_LFO_RATE_KEY,
  LE_SMP_AUX_LFO_SMOOTH,
  LE_SMP_AUX_LFO_ATTACK,
  LE_SMP_AUX_LFO_RETRIGGER,
  LE_SMP_AUX_LFO_WIDTH,
  LE_SMP_AUX_LFO_MOD, /* LE_SMP_MOD_FIELDS fields */
  LE_SMP_AUX_LFO_FIELDS = LE_SMP_AUX_LFO_MOD + LE_SMP_MOD_FIELDS
};

typedef enum le_sampler_param {
  LE_SMP_START = 0,          /* 0..1 of the zone */
  LE_SMP_LENGTH,             /* 0..1 */
  LE_SMP_LOOP_ON,            /* 0/1 */
  LE_SMP_LOOP_LENGTH,        /* 0..1 */
  LE_SMP_LOOP_FADE,          /* 0..1 */
  LE_SMP_REVERSE,            /* 0/1 */
  LE_SMP_SNAP,               /* 0/1 */
  LE_SMP_INTERPOLATION,      /* 0 none, 1 linear, 2 cubic, 3 */
  LE_SMP_CONST_POWER_FADE,   /* 0/1: the loop's crossfade */
  LE_SMP_TRANSPOSE,          /* semitones, -48..48 */
  LE_SMP_FINE,               /* cents, -50..50 */
  LE_SMP_PITCH_LFO,          /* 0..1 */
  LE_SMP_PITCH_ENV_ON,       /* 0/1 */
  LE_SMP_PITCH_ENV,          /* LE_SMP_ENV_FIELDS fields */
  LE_SMP_PITCH_ENV_AMOUNT = LE_SMP_PITCH_ENV + LE_SMP_ENV_FIELDS, /* semitones, -48..48 */
  LE_SMP_FILTER_ON,          /* 0/1 */
  LE_SMP_FILTER_TYPE,        /* 0 Lowpass, 1 Highpass, 2 Bandpass, 3 Notch, 4 Morph */
  LE_SMP_FILTER_CIRCUIT_LPHP, /* 0 Clean, 1 OSR, 2 MS2, 3 SMP, 4 PRD */
  LE_SMP_FILTER_CIRCUIT_BPNOMO, /* 0 Clean, 1 OSR */
  LE_SMP_FILTER_SLOPE,       /* 0: 12 dB, 1: 24 dB */
  LE_SMP_FILTER_FREQ,        /* Hz, 30..22000 */
  LE_SMP_FILTER_RES,         /* 0..1.25 */
  LE_SMP_FILTER_MORPH,       /* 0..1 */
  LE_SMP_FILTER_DRIVE,       /* dB, 0..24 */
  LE_SMP_FILTER_ENV_ON,      /* 0/1 */
  LE_SMP_FILTER_ENV,         /* LE_SMP_ENV_FIELDS fields */
  LE_SMP_FILTER_ENV_AMOUNT = LE_SMP_FILTER_ENV + LE_SMP_ENV_FIELDS, /* semitones, -72..72 */
  LE_SMP_FILTER_KEY,         /* 0..1 */
  LE_SMP_FILTER_VEL,         /* 0..1 */
  LE_SMP_FILTER_LFO,         /* semitones, 0..24 */
  LE_SMP_FILTER_LEGACY_TYPE, /* 0..6: the type in the older filters' numbering; with the filter
                              * on, 1, 3 and 5 play 6 dB quieter */
  LE_SMP_VOLUME,             /* dB, -36..36 */
  LE_SMP_VOLUME_VEL,         /* 0..1 */
  LE_SMP_VOLUME_KEY,         /* -1..1 */
  LE_SMP_VOLUME_LFO,         /* 0..1 */
  LE_SMP_PAN,                /* -1..1 */
  LE_SMP_PAN_KEY,            /* -1..1 */
  LE_SMP_PAN_RANDOM,         /* 0..1 */
  LE_SMP_PAN_LFO,            /* 0..1 */
  LE_SMP_AMP_ENV,            /* LE_SMP_ENV_FIELDS fields */
  LE_SMP_ONE_SHOT_FADE_IN = LE_SMP_AMP_ENV + LE_SMP_ENV_FIELDS, /* ms, 0..2000 */
  LE_SMP_ONE_SHOT_SUSTAIN_MODE, /* 0 Trigger, 1 Gate */
  LE_SMP_ONE_SHOT_FADE_OUT,  /* ms, 0..2000 */
  LE_SMP_LFO_ON,             /* 0/1 */
  LE_SMP_LFO_TYPE,           /* 0 Sine, 1 Square, 2 Triangle, 3 Saw Down, 4 Saw Up, 5 S&H */
  LE_SMP_LFO_RATE,           /* Hz, 0.01..30 */
  LE_SMP_LFO_RATE_TYPE,      /* 0 Hz, 1 tempo */
  LE_SMP_LFO_BEAT_RATE,      /* 0..21 */
  LE_SMP_LFO_STEREO_MODE,    /* 0 Phase, 1 Spin */
  LE_SMP_LFO_SPIN,           /* 0..0.5 */
  LE_SMP_LFO_PHASE,          /* degrees, 0..360 */
  LE_SMP_LFO_OFFSET,         /* degrees, 0..360 */
  LE_SMP_LFO_RATE_KEY,       /* 0..1 */
  LE_SMP_LFO_SMOOTH,         /* 0..1 */
  LE_SMP_LFO_ATTACK,         /* ms, 0.1..20000 */
  LE_SMP_LFO_RETRIGGER,      /* 0/1 */
  LE_SMP_LFO_WIDTH,          /* 0..1 */
  LE_SMP_AUX_LFO,            /* LFO 2 and LFO 3, LE_SMP_AUX_LFO_FIELDS each */
  /* the connections of the key, the velocity, the release velocity and six
   * controllers (pressure, pitch bend, mod wheel, CC 4, CC 74, the note's
   * own pitch bend), LE_SMP_MOD_FIELDS each */
  LE_SMP_MOD_KEY = LE_SMP_AUX_LFO + 2 * LE_SMP_AUX_LFO_FIELDS,
  LE_SMP_MOD_VEL = LE_SMP_MOD_KEY + LE_SMP_MOD_FIELDS,
  LE_SMP_MOD_REL_VEL = LE_SMP_MOD_VEL + LE_SMP_MOD_FIELDS,
  LE_SMP_MOD_CTRL = LE_SMP_MOD_REL_VEL + LE_SMP_MOD_FIELDS,
  LE_SMP_VOICES = LE_SMP_MOD_CTRL + 6 * LE_SMP_MOD_FIELDS, /* 0..13 */
  LE_SMP_RETRIGGER,          /* 0/1 */
  LE_SMP_RESOLUTION,         /* 0..7: the modulation's step */
  LE_SMP_SPREAD,             /* %, 0..100 */
  LE_SMP_ZONE_SHIFT,         /* semitones, -48..48 */
  LE_SMP_GLIDE_MODE,         /* 0 Off, 1 Glide, 2 Portamento */
  LE_SMP_GLIDE_TIME,         /* ms, 0.1..10000 */
  LE_SMP_BEND_RANGE,         /* semitones, 0..48 */
  LE_SMP_ENV_TIME,           /* %, -100..100 */
  LE_SMP_ENV_TIME_KEY,       /* %, -100..100 */
  LE_SMP_ENV_TIME_ATTACK,    /* 0/1 */
  LE_SMP_PLAYBACK_MODE,      /* 0 Classic, 1 One-Shot, 2 Slicing (plays as Classic) */
  /* Sampler's oscillator: frequency modulation of the sample's reading, or
   * amplitude and ring modulation of its level */
  LE_SMP_OSC_ON,             /* 0/1 */
  LE_SMP_OSC_MODE,           /* 0 FM, 1 AM/RM */
  LE_SMP_OSC_TYPE,           /* 0..20: Operator's waves in their order */
  LE_SMP_OSC_VOLUME,         /* 0.000316..1 */
  LE_SMP_OSC_VOLUME_VEL,     /* 0..1 */
  LE_SMP_OSC_FIXED,          /* 0/1: a fixed frequency */
  LE_SMP_OSC_COARSE,         /* -2..48: the ratio; 0, -1 and -2 are 1/2, 1/4 and 1/8 */
  LE_SMP_OSC_FINE,           /* 0..1000: thousandths of the ratio */
  LE_SMP_OSC_FREQ,           /* Hz, 10..1000, fixed */
  LE_SMP_OSC_FREQ_MUL,       /* 0..4: x0.001, x0.01, x0.1, x1, x10 */
  LE_SMP_OSC_ENV,            /* LE_SMP_ENV_FIELDS fields, levels 0.000316..1 */
  /* Sampler's shaper */
  LE_SMP_SHAPER_ON = LE_SMP_OSC_ENV + LE_SMP_ENV_FIELDS, /* 0/1 */
  LE_SMP_SHAPER_TYPE,        /* 0 Soft, 1 Hard, 2 Sine, 3 4 Bit */
  LE_SMP_SHAPER_AMOUNT,      /* %, 0..100 */
  LE_SMP_SHAPER_STRUCTURE,   /* 0: before the filter, 1: after it */
  /* Sampler's auxiliary envelope, a modulation source */
  LE_SMP_AUX_ENV_ON,         /* 0/1 */
  LE_SMP_AUX_ENV,            /* LE_SMP_ENV_FIELDS fields, levels 0..1 */
  LE_SMP_MOD_AUX_ENV = LE_SMP_AUX_ENV + LE_SMP_ENV_FIELDS, /* LE_SMP_MOD_FIELDS fields */
  /* 0/1. 1 (Simpler's): LE_SMP_START..LE_SMP_LOOP_FADE set the region and
   * the loop over the whole zone. 0 (Sampler's): each zone plays its own
   * region and loops, which the sample offset, loop start, loop length and
   * release loop targets move */
  LE_SMP_LOOP_MODULATED = LE_SMP_MOD_AUX_ENV + LE_SMP_MOD_FIELDS,
  /* 0..127, the selector a note's zones are chosen by (each zone's
   * selector range), before the sample selector target moves it */
  LE_SMP_SAMPLE_SELECTOR,
  /* 0 linear, 1 sine: the curve of the zones' key, velocity and selector
   * crossfades */
  LE_SMP_LAYER_CROSSFADE,
  LE_SAMPLER_PARAMS
} le_sampler_param;

/* A zone's settings (le_engine_add_instrument_sample), in this order. Keys
 * and velocities are MIDI numbers, positions are sample frames. */
typedef enum le_sampler_zone_setting {
  LE_SMP_ZONE_KEY_MIN = 0,
  LE_SMP_ZONE_KEY_MAX,
  LE_SMP_ZONE_KEY_FADE_MIN,
  LE_SMP_ZONE_KEY_FADE_MAX,
  LE_SMP_ZONE_VEL_MIN,
  LE_SMP_ZONE_VEL_MAX,
  LE_SMP_ZONE_VEL_FADE_MIN,
  LE_SMP_ZONE_VEL_FADE_MAX,
  LE_SMP_ZONE_SEL_MIN,
  LE_SMP_ZONE_SEL_MAX,
  LE_SMP_ZONE_SEL_FADE_MIN,
  LE_SMP_ZONE_SEL_FADE_MAX,
  LE_SMP_ZONE_ROOT_KEY,
  LE_SMP_ZONE_DETUNE,        /* cents */
  LE_SMP_ZONE_TUNE_SCALE,    /* %, 100: a semitone a key */
  LE_SMP_ZONE_PAN,           /* -1..1 */
  LE_SMP_ZONE_VOLUME,        /* linear */
  LE_SMP_ZONE_START,
  LE_SMP_ZONE_END,           /* the last frame played */
  LE_SMP_ZONE_SUSTAIN_START,
  LE_SMP_ZONE_SUSTAIN_END,
  LE_SMP_ZONE_SUSTAIN_MODE,  /* 0 off, 1 forward, 2 back and forth */
  LE_SMP_ZONE_SUSTAIN_FADE,  /* frames */
  LE_SMP_ZONE_SUSTAIN_DETUNE, /* cents */
  LE_SMP_ZONE_RELEASE_START,
  LE_SMP_ZONE_RELEASE_END,
  LE_SMP_ZONE_RELEASE_MODE,  /* 0 leaves the sustain loop, 1 forward, 2 back and forth, 3 keeps it */
  LE_SMP_ZONE_RELEASE_FADE,
  LE_SMP_ZONE_RELEASE_DETUNE,
  LE_SMP_ZONE_LINK,          /* 0/1: with a sustain loop, the zone starts at the loop's start */
  LE_SAMPLER_ZONE_SETTINGS
} le_sampler_zone_setting;

/* The most zones one sample set holds. */
#define LE_SAMPLER_ZONES_MAX 128
/* The most frames one zone's sample holds (about 50 minutes at 44.1 kHz). */
#define LE_SAMPLER_FRAMES_MAX (1 << 27)
/* The most transient markers one zone's sample holds. */
#define LE_SAMPLER_MARKERS_MAX (1 << 20)
/* The most warp markers one zone holds. */
#define LE_SAMPLER_WARP_POINTS_MAX 4096

/* How a warped zone follows the song's tempo: in segments, each at the
 * note's pitch, or by the speed it is read at. */
typedef enum le_sampler_warp_mode {
  LE_SAMPLER_WARP_BEATS = 0,
  LE_SAMPLER_WARP_REPITCH,
  LE_SAMPLER_WARP_MODES
} le_sampler_warp_mode;

/* What fills the time a segment leaves when the song is slower than the
 * sample: silence, or the segment's second half over again, forward or back
 * and forth. */
typedef enum le_sampler_warp_repeat {
  LE_SAMPLER_WARP_REPEAT_OFF = 0,
  LE_SAMPLER_WARP_REPEAT_FORWARD,
  LE_SAMPLER_WARP_REPEAT_BACK_AND_FORTH,
  LE_SAMPLER_WARP_REPEATS
} le_sampler_warp_repeat;

/* A zone's warping. The markers tie `point_count` (2 to
 * LE_SAMPLER_WARP_POINTS_MAX) frames to the beats they fall on, both
 * ascending. A segment is `grid` beats long (0..64), or, when that is 0,
 * runs from one transient to the next: `onsets` holds `onset_count`
 * ascending frames within the sample (none plays quarter beats). `envelope`
 * is 0..1: how long each segment takes to die away, or 1 to hold its level.
 * Re-Pitch reads only the markers. */
typedef struct le_sampler_warp {
  int32_t mode;   /* le_sampler_warp_mode */
  int32_t repeat; /* le_sampler_warp_repeat */
  double grid;
  float envelope;
  int32_t point_count;
  const double* frames;
  const double* beats;
  const int32_t* onsets;
  int32_t onset_count;
} le_sampler_warp;

/* The drum sampler (SEG-109): Impulse's eight sample pads. The device's
 * four settings come first, then each pad's LE_IMP_PAD_FIELDS settings, pad
 * after pad (LE_IMP_PAD_INDEX). Its samples are set apart
 * (le_engine_begin_pad_samples). Values are in the units Live's presets
 * store: dB, semitones, ms, Hz, -1..1 and 0..1 amounts, switches 0/1. */
typedef enum le_impulse_param {
  LE_IMP_GLOBAL_VOLUME = 0, /* dB, -36..36 */
  LE_IMP_GLOBAL_TIME,       /* -1..1: decays x 2^time, added to every stretch */
  LE_IMP_GLOBAL_PITCH,      /* semitones, -48..48 */
  LE_IMP_LINK_7_8,          /* 0/1: pads 7 and 8 choke each other */
  LE_IMP_PADS_BASE,
  LE_IMPULSE_PARAMS = LE_IMP_PADS_BASE + 8 * 25
} le_impulse_param;

/* A pad's settings, from LE_IMP_PAD_INDEX(pad, 0). */
enum {
  LE_IMP_START = 0,     /* ms, 0..100 */
  LE_IMP_SOFT,          /* 0/1: a 20 ms fade-in */
  LE_IMP_TUNE,          /* semitones, -48..48 */
  LE_IMP_TUNE_VEL,      /* 0..1 */
  LE_IMP_TUNE_RANDOM,   /* 0..1 */
  LE_IMP_STRETCH_MODE,  /* 0 Mode A (slices), 1 Mode B (grains) */
  LE_IMP_STRETCH,       /* -1..1 */
  LE_IMP_STRETCH_VEL,   /* -1..1 */
  LE_IMP_SAT_ON,        /* 0/1 */
  LE_IMP_DRIVE,         /* dB, 0..36 */
  LE_IMP_FILTER_ON,     /* 0/1 */
  LE_IMP_FILTER_TYPE,   /* 0 LP 12, 1 LP 24, 2 BP 6, 3 BP 12, 4 HP 12, 5 HP 24, 6 Notch */
  LE_IMP_FILTER_FREQ,   /* Hz, 30..18500 */
  LE_IMP_FILTER_RES,    /* 0.3..10 */
  LE_IMP_FILTER_VEL,    /* 0..1 */
  LE_IMP_FILTER_RANDOM, /* 0..1 */
  LE_IMP_DECAY_MODE,    /* 0 Trigger, 1 Gate */
  LE_IMP_DECAY,         /* ms, 5..10000 */
  LE_IMP_PAN,           /* -1..1 */
  LE_IMP_PAN_VEL,       /* 0..1 */
  LE_IMP_PAN_RANDOM,    /* 0..1 */
  LE_IMP_VOLUME,        /* dB, -36..36 */
  LE_IMP_VOLUME_VEL,    /* 0..1 */
  LE_IMP_SOLO,          /* 0/1 */
  LE_IMP_MUTE,          /* 0/1 */
  LE_IMP_PAD_FIELDS
};

/* Setting `field` of pad `pad` (0..7). */
#define LE_IMP_PAD_INDEX(pad, field) (LE_IMP_PADS_BASE + (pad) * LE_IMP_PAD_FIELDS + (field))

/* Live's Drum Sampler (SEG-109): one sample, played by one voice through one
 * of nine effects, a filter and an envelope. Its sample is pad 0's
 * (le_engine_begin_pad_samples). Values are in the units Live's presets
 * store. */
typedef enum le_drum_sampler_param {
  LE_DRS_GAIN = 0,       /* linear, 0..16 */
  LE_DRS_TRANSPOSE,      /* semitones, -48..48 */
  LE_DRS_DETUNE,         /* semitones, -0.5..0.5 */
  LE_DRS_VOLUME_VEL,     /* 0..1 */
  LE_DRS_MOD_SOURCE,     /* 0 velocity, 1 slide (at rest: Segno sends none) */
  LE_DRS_MOD_TARGET,     /* LE_DRS_TARGET_* */
  LE_DRS_MOD_AMOUNT,     /* -1..1 */
  LE_DRS_FILTER_ON,      /* 0/1 */
  LE_DRS_FILTER_FREQ,    /* Hz, 30..22000 */
  LE_DRS_FILTER_RES,     /* 0..0.9 */
  LE_DRS_FILTER_TYPE,    /* 0 low-pass 12 dB, 1 low-pass 24 dB, 2 high-pass 24 dB, 3 peak */
  LE_DRS_FILTER_PEAK,    /* the peak's linear gain, 0.251..3.981 */
  LE_DRS_ATTACK,         /* s, 0.0001..20 */
  LE_DRS_HOLD,           /* s, 0.001..60; 60 holds without an end */
  LE_DRS_DECAY,          /* s, 0.001..60 */
  LE_DRS_ENV_MODE,       /* 0 trigger, 1 gate */
  LE_DRS_START,          /* 0..1 of the sample */
  LE_DRS_LENGTH,         /* 0..1 of the sample */
  LE_DRS_VOLUME,         /* dB, -36..36 */
  LE_DRS_PAN,            /* -1..1 */
  LE_DRS_FX_ON,          /* 0/1 */
  LE_DRS_FX_TYPE,        /* 0..8: the pairs below, in their order */
  LE_DRS_STRETCH_FACTOR, /* 1..20 */
  LE_DRS_STRETCH_GRAIN,  /* s, 0.005..0.3 */
  LE_DRS_LOOP_OFFSET,    /* 0..1 of the part it plays */
  LE_DRS_LOOP_LENGTH,    /* s, 0.01..0.5 */
  LE_DRS_PITCH_AMOUNT,   /* -1..1: 4 octaves either way */
  LE_DRS_PITCH_DECAY,    /* s, 0.005..2 */
  LE_DRS_PUNCH_AMOUNT,   /* 0..1 */
  LE_DRS_PUNCH_TIME,     /* s, 0.06..1 */
  LE_DRS_8BIT_RATE,      /* Hz, 1000..30000 */
  LE_DRS_8BIT_DECAY,     /* s, 0.01..5 */
  LE_DRS_FM_AMOUNT,      /* 0..1 */
  LE_DRS_FM_FREQ,        /* Hz, 10..4500 */
  LE_DRS_RING_AMOUNT,    /* 0..1 */
  LE_DRS_RING_FREQ,      /* Hz, 1..5000 */
  LE_DRS_SUB_AMOUNT,     /* 0..1 */
  LE_DRS_SUB_FREQ,       /* Hz, 30..120 */
  LE_DRS_NOISE_AMOUNT,   /* 0..1 */
  LE_DRS_NOISE_FREQ,     /* Hz, 180..15000 */
  LE_DRUM_SAMPLER_PARAMS
} le_drum_sampler_param;

/* What the Drum Sampler's modulation moves. */
enum {
  LE_DRS_TARGET_FILTER = 0, /* the filter's frequency */
  LE_DRS_TARGET_ATTACK,
  LE_DRS_TARGET_HOLD,
  LE_DRS_TARGET_DECAY,
  LE_DRS_TARGET_FX1, /* the effect's first setting */
  LE_DRS_TARGET_FX2, /* and its second */
};

/* A pad sample's settings (le_engine_add_pad_sample), in this order: the
 * pad (0..7), and the frames it plays from and to (which the Drum Sampler
 * does not read: its own settings say). */
typedef enum le_pad_sample_setting {
  LE_PAD_SAMPLE_PAD = 0,
  LE_PAD_SAMPLE_START,
  LE_PAD_SAMPLE_END,
  LE_PAD_SAMPLE_SETTINGS
} le_pad_sample_setting;

/* The most parameters any device takes. */
#define LE_INST_DEVICE_MAX_PARAMS LE_MELD_PARAMS

/* Reads the value each parameter of device `device` (LE_INST_DEVICE_*) starts
 * at, in its le_<device>_param order, into `out`: `count` floats, exactly the
 * device's parameter count. The same values le_engine_set_instrument_device
 * gives a slot for NULL. A pure read, from any thread. Returns LE_OK or
 * LE_ERR_INVALID (no such device, a wrong count or a NULL `out`). */
LE_EXPORT int32_t le_inst_device_defaults(int32_t device, float* out,
                                          int32_t count);

/* Gives `slot` device `device` (LE_INST_DEVICE_DRIFT, _OPERATOR, _MELD,
 * _ANALOG, _ELECTRIC, _TENSION, _COLLISION, _WAVETABLE, _SAMPLER, _IMPULSE,
 * _RACK or _DRUM_SAMPLER) with `values`
 * (the device's parameter count of them, in its le_<device>_param order:
 * LE_DRIFT_PARAMS, LE_OPERATOR_PARAMS, LE_MELD_PARAMS, LE_ANALOG_PARAMS,
 * LE_ELECTRIC_PARAMS, LE_TENSION_PARAMS, LE_COLLISION_PARAMS, LE_WT_PARAMS or
 * LE_SAMPLER_PARAMS, LE_IMPULSE_PARAMS or LE_DRUM_SAMPLER_PARAMS, none for a rack; NULL: the
 * device's defaults; each clamped to its range). Ends a patch or device the slot
 * played (its voices fade). Returns LE_OK, LE_ERR_INVALID (a bad slot,
 * device or NaN value), LE_ERR_CAPACITY (the note-on ring is full: nothing
 * changed, retry) or LE_ERR_NOT_RUNNING before configure. */
LE_EXPORT int32_t le_engine_set_instrument_device(le_engine* engine,
                                                  int32_t slot, int32_t device,
                                                  const float* values);

/* Sets parameter `param` (the device's le_*_param) of the device `slot` plays to
 * `value` (clamped to its range), applied from the next block. Returns LE_OK,
 * LE_ERR_INVALID, LE_ERR_NO_INSTRUMENT (the slot plays no device) or
 * LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_set_instrument_device_param(le_engine* engine,
                                                        int32_t slot,
                                                        int32_t param,
                                                        float value);

/* Sets every parameter of the device `slot` plays to `values` (the device's
 * parameter count of them, as le_engine_set_instrument_device takes them, each
 * clamped to its range), applied together from the next block; its voices
 * sound on. For several parameters at once: Operator builds a drawn wave once,
 * not once per harmonic. Returns LE_OK, LE_ERR_INVALID (a bad slot, NULL or a
 * NaN value: nothing changed), LE_ERR_NO_INSTRUMENT or LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_set_instrument_device_params(le_engine* engine,
                                                         int32_t slot,
                                                         const float* values);

/* Hands Wavetable oscillator `osc` (0, 1) of slot `slot` its wavetable (with
 * `chain` 0 or more: of that chain of the rack the slot was begun last,
 * le_engine_begin_instrument_rack; -1: of the slot itself):
 * `frames` frames of 1024 samples, frame after frame (at most 256; 0 frames
 * goes back to the built-in table: a sine, a triangle, a saw and a square).
 * Built into spectra on the calling thread, off the audio thread, and taken
 * up at the slot's next block; the slot keeps it until another is handed
 * over, whatever device it plays meanwhile. Returns LE_OK or LE_ERR_INVALID
 * (a bad slot, oscillator or frame count, or NULL samples for frames). */
LE_EXPORT int32_t le_engine_set_instrument_wavetable(le_engine* engine, int32_t slot,
                                                     int32_t chain, int32_t osc, const float* samples,
                                                     int32_t frames);

/* The sample player's samples for slot `slot`, handed over in three calls
 * (with `chain` 0 or more, for that chain of the rack begun last on the slot,
 * le_engine_begin_instrument_rack; -1: for the slot itself),
 * all off the audio thread and from one thread at a time:
 * le_engine_begin_instrument_samples starts a new set (dropping a set begun
 * and not committed), le_engine_add_instrument_sample copies one zone into
 * it, le_engine_share_instrument_sample adds one that plays the sample of an
 * earlier zone of the set (`of`, counted from 0) and copies nothing, and le_engine_commit_instrument_samples hands it to the audio thread,
 * which takes it at the slot's next block (the voices of the set it played
 * fade). A committed set with no zones plays silence, as does a slot that
 * was never given one. The slot keeps its set until another is committed,
 * whatever device it plays meanwhile; a set the audio thread let go is
 * freed by the next of these calls on this slot (or le_engine_destroy).
 *
 * `zone` holds the LE_SAMPLER_ZONE_SETTINGS settings in le_sampler_zone_setting
 * order. The sample is `frames` frames of `channels` (1 or 2) interleaved
 * channels at `sample_rate` Hz, as 16-bit integers (`int16`) or floats
 * (`float32`): exactly one of the two. 16-bit samples stay 16-bit.
 * `markers` holds the sample's `marker_count` transient markers (frames,
 * ascending, each within 0..frames; at most LE_SAMPLER_MARKERS_MAX, NULL when
 * there are none): Snap moves the start, the end and the loop's start to
 * them. `warp` stretches the sample to the song's tempo, unless the device
 * plays it backward; NULL plays it as it is.
 * Each returns LE_OK, or LE_ERR_INVALID (a bad slot or argument, a NaN
 * setting, no set begun, or a set that already holds LE_SAMPLER_ZONES_MAX
 * zones) or LE_ERR_CAPACITY (out of memory: the zone is not added). */
LE_EXPORT int32_t le_engine_begin_instrument_samples(le_engine* engine, int32_t slot, int32_t chain);
LE_EXPORT int32_t le_engine_add_instrument_sample(le_engine* engine, int32_t slot,
                                                  int32_t chain, const float* zone, const int16_t* int16,
                                                  const float* float32, int32_t frames,
                                                  int32_t channels, double sample_rate,
                                                  const int32_t* markers,
                                                  int32_t marker_count,
                                                  const le_sampler_warp* warp);
LE_EXPORT int32_t le_engine_share_instrument_sample(le_engine* engine, int32_t slot,
                                                    int32_t chain, const float* zone, int32_t of,
                                                    const int32_t* markers,
                                                    int32_t marker_count,
                                                    const le_sampler_warp* warp);
LE_EXPORT int32_t le_engine_commit_instrument_samples(le_engine* engine, int32_t slot, int32_t chain);

/* The samples `device` (LE_INST_DEVICE_IMPULSE or _DRUM_SAMPLER) plays on
 * slot `slot` or a chain of its rack, handed over as the sample player's are
 * (le_engine_begin_instrument_samples): begin, one add for each pad that has
 * a sample, commit. A pad given no sample is silent.
 * le_engine_share_pad_sample gives a pad the sample pad `of` was given, and
 * copies nothing.
 * `zone` holds the LE_PAD_SAMPLE_SETTINGS settings in le_pad_sample_setting
 * order; a pad given two samples plays the last. The Drum Sampler plays pad
 * 0 alone.
 * `markers` are `marker_count` frames (at most LE_SAMPLER_MARKERS_MAX, in
 * order, none negative) where the sample's slices start, the last one its
 * end, as Impulse's Mode A plays them; none (0, and NULL) plays slices of
 * 22.5 ms.
 * Each returns LE_OK, LE_ERR_INVALID (a bad device, slot or argument, a NaN
 * setting, no set begun) or LE_ERR_CAPACITY (out of memory: the sample is
 * not added). */
LE_EXPORT int32_t le_engine_begin_pad_samples(le_engine* engine, int32_t device, int32_t slot,
                                              int32_t chain);
LE_EXPORT int32_t le_engine_add_pad_sample(le_engine* engine, int32_t device, int32_t slot,
                                           int32_t chain, const double* zone,
                                           const int16_t* int16, const float* float32,
                                           int32_t frames, int32_t channels,
                                           int32_t sample_rate, const int32_t* markers,
                                           int32_t marker_count);
LE_EXPORT int32_t le_engine_share_pad_sample(le_engine* engine, int32_t device, int32_t slot,
                                             int32_t chain, const double* zone, int32_t of,
                                             const int32_t* markers, int32_t marker_count);
LE_EXPORT int32_t le_engine_commit_pad_samples(le_engine* engine, int32_t device, int32_t slot,
                                               int32_t chain);

/* ---- The effects after an instrument (SEG-109) ----------------------------
 * A slot plays its instrument through a strip of effects in series, as a
 * rack's chain does: whatever the slot plays (a patch, a kit or a device)
 * goes through them, on the slot's stereo bus. The strip is apart from the
 * instrument: changing one keeps the other. Values are in the units the
 * presets store. Parameter 0 of every effect is On; an effect that is off
 * passes its input through, and switching it fades over 5 ms. */

#define LE_INST_FX_MIXER 1     /* a chain's volume and pan */
#define LE_INST_FX_SATURATOR 2 /* le_ifx_saturator_param */
#define LE_INST_FX_DELAY 3     /* le_ifx_delay_param */
#define LE_INST_FX_REVERB 4    /* le_ifx_reverb_param */
#define LE_INST_FX_CHANNEL_EQ 5 /* le_ifx_channel_eq_param */
#define LE_INST_FX_CHORUS 6    /* le_ifx_chorus_param */
#define LE_INST_FX_PHASER 7    /* le_ifx_phaser_param */
#define LE_INST_FX_LIMITER 8   /* le_ifx_limiter_param */
#define LE_INST_FX_EQ_EIGHT 9  /* le_ifx_eq_eight_param */
#define LE_INST_FX_UTILITY 10  /* le_ifx_utility_param */
#define LE_INST_FX_COMPRESSOR 11 /* le_ifx_compressor_param */
#define LE_INST_FX_DRUM_BUSS 12 /* le_ifx_drum_buss_param */
#define LE_INST_FX_ECHO 13 /* le_ifx_echo_param */
#define LE_INST_FX_REDUX 14 /* le_ifx_redux_param */
#define LE_INST_FX_GLUE 15 /* le_ifx_glue_param */
#define LE_INST_FX_EQ_THREE 16 /* le_ifx_eq_three_param */
#define LE_INST_FX_HYBRID 17 /* le_ifx_hybrid_param */
#define LE_INST_FX_OVERDRIVE 18 /* le_ifx_overdrive_param */
#define LE_INST_FX_PEDAL 19 /* le_ifx_pedal_param */
#define LE_INST_FX_OLD_CHORUS 20 /* le_ifx_old_chorus_param */
#define LE_INST_FX_AUTO_PAN 21 /* le_ifx_auto_pan_param */
#define LE_INST_FX_SHIFTER 22 /* le_ifx_shifter_param */
#define LE_INST_FX_AUTO_FILTER 23 /* le_ifx_auto_filter_param */
#define LE_INST_FX_OLD_AUTO_FILTER 24 /* le_ifx_old_auto_filter_param */
#define LE_INST_FX_MULTIBAND 25 /* le_ifx_multiband_param */
#define LE_INST_FX_GRAIN_DELAY 26 /* le_ifx_grain_delay_param */
#define LE_INST_FX_EROSION 27 /* le_ifx_erosion_param */
#define LE_INST_FX_TUBE 28 /* le_ifx_tube_param */
#define LE_INST_FX_VINYL 29 /* le_ifx_vinyl_param */
#define LE_INST_FX_GATE 30 /* le_ifx_gate_param */
#define LE_INST_FX_OLD_FLANGER 31 /* le_ifx_old_flanger_param */
#define LE_INST_FX_OLD_PHASER 32 /* le_ifx_old_phaser_param */
#define LE_INST_FX_OLD_REDUX 33 /* le_ifx_old_redux_param */
#define LE_INST_FX_FILTER_DELAY 34 /* le_ifx_filter_delay_param */
#define LE_INST_FX_ROAR 35 /* le_ifx_roar_param */
#define LE_INST_FX_SPECTRAL_TIME 36 /* le_ifx_spectral_time_param */
#define LE_INST_FX_VOCODER 37 /* le_ifx_vocoder_param */
#define LE_INST_FX_RESONATORS 38 /* le_ifx_resonators_param */
#define LE_INST_FX_CORPUS 39 /* le_ifx_corpus_param */
#define LE_INST_FX_BEAT_REPEAT 40 /* le_ifx_beat_repeat_param */
#define LE_INST_FX_SPECTRAL_RESONATOR 41 /* le_ifx_spectral_resonator_param */

/* The most effects one slot takes. */
#define LE_INST_FX_MAX 24

/* LE_INST_FX_MIXER's parameters. */
typedef enum le_ifx_mixer_param {
  LE_IFX_MIXER_ON = 0,
  LE_IFX_MIXER_VOLUME, /* a gain, 0..2, 1 */
  LE_IFX_MIXER_PAN,    /* -1..1, 0; constant power, the centre at the volume */
  LE_IFX_MIXER_PARAMS
} le_ifx_mixer_param;

/* LE_INST_FX_SATURATOR's parameters: each one's range, then its default. */
typedef enum le_ifx_saturator_param {
  LE_IFX_SAT_ON = 0,
  LE_IFX_SAT_PRE_DRIVE,   /* dB before the curve, -36..36, 0 */
  LE_IFX_SAT_PRE_DC,      /* a DC filter before it, 0 */
  LE_IFX_SAT_TYPE,        /* the curve, 0: 0 Analog Clip, 1 Soft Sine, 2 Bass Shaper,
                          * 3 Medium Curve, 4 Hard Curve, 5 Sinoid Fold, 6 Digital Clip,
                          * 7 Waveshaper */
  LE_IFX_SAT_COLOR_ON,    /* the two bells around it, 0 */
  LE_IFX_SAT_BASE_DRIVE,  /* the low bell, dB, -36..36, 0 */
  LE_IFX_SAT_COLOR_FREQ,  /* the high bell's centre, 30..18500 Hz, 1000 */
  LE_IFX_SAT_COLOR_WIDTH, /* 0..1, 0.3 */
  LE_IFX_SAT_COLOR_DEPTH, /* its gain, dB, -24..24, 0 */
  LE_IFX_SAT_POST_CLIP,   /* 0 none, 1 soft, 2 hard; 0 */
  LE_IFX_SAT_POST_DRIVE,  /* dB at the end, -36..0, 0 */
  LE_IFX_SAT_DRY_WET,     /* 0..1, 1 */
  LE_IFX_SAT_THRESHOLD,   /* where Bass Shaper starts, dB, -50..0, -50 */
  LE_IFX_SAT_WS_DRIVE,    /* the Waveshaper's own from here, all 0..1; 1 */
  LE_IFX_SAT_WS_LIN,      /* 0.5 */
  LE_IFX_SAT_WS_CURVE,    /* 0 */
  LE_IFX_SAT_WS_DAMP,     /* 0 */
  LE_IFX_SAT_WS_PERIOD,   /* 0 */
  LE_IFX_SAT_WS_DEPTH,    /* 0 */
  LE_IFX_SAT_OVERSAMPLING, /* the curve at four times the rate, 1 */
  LE_IFX_SAT_PARAMS
} le_ifx_saturator_param;

/* LE_INST_FX_DELAY's parameters: each one's range, then its default. */
typedef enum le_ifx_delay_param {
  LE_IFX_DELAY_ON = 0,
  LE_IFX_DELAY_MODE,      /* how a new time is reached: 0 Repitch, 1 Fade, 2 Jump; 0 */
  LE_IFX_DELAY_LINK,      /* the right line takes the left one's time, 1 */
  LE_IFX_DELAY_PING_PONG, /* 0 */
  LE_IFX_DELAY_SYNC_L,    /* the time in sixteenths of the tempo, 1 */
  LE_IFX_DELAY_SYNC_R,
  LE_IFX_DELAY_TIME_L, /* the free time, 0.001..5 s, 0.375 */
  LE_IFX_DELAY_TIME_R,
  LE_IFX_DELAY_SIMPLE_TIME_L, /* with COMPATIBILITY 1, 1..300 ms, 100 */
  LE_IFX_DELAY_SIMPLE_TIME_R,
  LE_IFX_DELAY_PING_PONG_TIME_L, /* with COMPATIBILITY 2, 1..999 ms, 1 */
  LE_IFX_DELAY_PING_PONG_TIME_R,
  LE_IFX_DELAY_SIXTEENTH_L, /* 0..7 for 1, 2, 3, 4, 5, 6, 8 and 16 of them, 2 */
  LE_IFX_DELAY_SIXTEENTH_R, /* 3 */
  LE_IFX_DELAY_OFFSET_L,    /* a synced time's stretch, -0.333..0.333, 0 */
  LE_IFX_DELAY_OFFSET_R,
  LE_IFX_DELAY_COMPATIBILITY, /* 0 Delay, 1 Simple Delay, 2 Ping Pong Delay; 0 */
  LE_IFX_DELAY_FEEDBACK,      /* 0..0.95, 0.5 */
  LE_IFX_DELAY_FREEZE,        /* 0 */
  LE_IFX_DELAY_FILTER_ON,     /* the band the feedback passes, 1 */
  LE_IFX_DELAY_FILTER_FREQ,   /* its centre, 50..18000 Hz, 1000 */
  LE_IFX_DELAY_FILTER_WIDTH,  /* 0.5..9 octaves, 8 */
  LE_IFX_DELAY_MOD_FREQ,      /* 0.01..40 Hz, 0.5 */
  LE_IFX_DELAY_MOD_TIME,      /* 0..1, 0 */
  LE_IFX_DELAY_MOD_FILTER,    /* 0..1, 0 */
  LE_IFX_DELAY_DRY_WET,       /* 0..1, 0.5 */
  LE_IFX_DELAY_DRY_WET_MODE,  /* 0 the gains sum to 1, 1 their powers do; 0 */
  LE_IFX_DELAY_ECO,           /* 0 */
  LE_IFX_DELAY_PARAMS
} le_ifx_delay_param;

/* LE_INST_FX_REVERB's parameters: each one's range, then its default. */
typedef enum le_ifx_reverb_param {
  LE_IFX_REVERB_ON = 0,
  LE_IFX_REVERB_PREDELAY,      /* 0.5..250 ms, 2.5 */
  LE_IFX_REVERB_LOW_CUT_ON,    /* the input's band, its low edge, 0 */
  LE_IFX_REVERB_HIGH_CUT_ON,   /* and its high edge, 1 */
  LE_IFX_REVERB_BAND_FREQ,     /* its centre, 50..18000 Hz, 830 */
  LE_IFX_REVERB_BAND_WIDTH,    /* 0.5..9 octaves, 5.85 */
  LE_IFX_REVERB_SPIN_ON,       /* the early reflections move, 1 */
  LE_IFX_REVERB_SPIN_RATE,     /* 0.074..1.3 Hz, 0.2977 */
  LE_IFX_REVERB_SPIN_AMOUNT,   /* 2..55, 17.5 */
  LE_IFX_REVERB_SHAPE,         /* how soon the early sound gives way, 0..1, 0.5 */
  LE_IFX_REVERB_HIGH_ON,       /* the tail's high filter, 1 */
  LE_IFX_REVERB_HIGH_TYPE,     /* 0 a shelf, 1 a low-pass; 0 */
  LE_IFX_REVERB_HIGH_FREQ,     /* 20..16000 Hz, 4500 */
  LE_IFX_REVERB_HIGH_GAIN,     /* 0.2..1, 0.7 */
  LE_IFX_REVERB_LOW_ON,        /* the tail's low shelf, 0 */
  LE_IFX_REVERB_LOW_FREQ,      /* 20..15000 Hz, 90 */
  LE_IFX_REVERB_LOW_GAIN,      /* 0.2..1, 0.75 */
  LE_IFX_REVERB_CHORUS_ON,     /* the tail moves, 1 */
  LE_IFX_REVERB_CHORUS_RATE,   /* 0.01..8 Hz, 0.02 */
  LE_IFX_REVERB_CHORUS_AMOUNT, /* 0.01..4, 0.02 */
  LE_IFX_REVERB_DECAY,         /* 200..60000 ms, 1200 */
  LE_IFX_REVERB_DIFFUSION,     /* 0.001..0.96, 0.6 */
  LE_IFX_REVERB_SCALE,         /* the diffusion's, 0.05..1, 0.4 */
  LE_IFX_REVERB_FREEZE,        /* 0 */
  LE_IFX_REVERB_FLAT,          /* a frozen tail skips its filters, 1 */
  LE_IFX_REVERB_CUT,           /* a frozen tail takes nothing in, 1 */
  LE_IFX_REVERB_SIZE,          /* 0.222..500, 100 */
  LE_IFX_REVERB_SMOOTHING,     /* a new size: 0 at once, 1 slow, 2 fast; 2 */
  LE_IFX_REVERB_STEREO,        /* 0..120, 100 */
  LE_IFX_REVERB_DENSITY,       /* 0..3 for 4, 6, 8 and 10 lines, 1 */
  LE_IFX_REVERB_REFLECT,       /* the early sound's level, 0.03..1.9953, 1 */
  LE_IFX_REVERB_DIFFUSE,       /* the tail's, 0.03..1.9953, 1 */
  LE_IFX_REVERB_DRY_WET,       /* 0..1, 0.55 */
  LE_IFX_REVERB_PARAMS
} le_ifx_reverb_param;

/* LE_INST_FX_CHANNEL_EQ's parameters: each one's range, then its default.
 * The gains are linear. */
typedef enum le_ifx_channel_eq_param {
  LE_IFX_CEQ_ON = 0,
  LE_IFX_CEQ_LOW_CUT,  /* below 80 Hz, 0 */
  LE_IFX_CEQ_LOW,      /* the low shelf's gain, 0.18..5.6, 1 */
  LE_IFX_CEQ_MID,      /* the bell's, 0.25..4, 1 */
  LE_IFX_CEQ_MID_FREQ, /* 120..7500 Hz, 1500 */
  LE_IFX_CEQ_HIGH,     /* the high shelf's, 0.18..5.6, 1 */
  LE_IFX_CEQ_GAIN,     /* 0.25..4, 1 */
  LE_IFX_CEQ_PARAMS
} le_ifx_channel_eq_param;

/* LE_INST_FX_CHORUS's parameters: each one's range, then its default. */
typedef enum le_ifx_chorus_param {
  LE_IFX_CHO_ON = 0,
  LE_IFX_CHO_MODE,         /* 0 Chorus, 1 Ensemble, 2 Vibrato; 0 */
  LE_IFX_CHO_SHAPE,        /* Vibrato's, a sine to a triangle, 0..1, 0 */
  LE_IFX_CHO_RATE,         /* 0.1..15 Hz, 0.9 */
  LE_IFX_CHO_AMOUNT,       /* 0..1, 0.5 */
  LE_IFX_CHO_FEEDBACK,     /* not in Vibrato, 0..0.99, 0 */
  LE_IFX_CHO_INVERT,       /* the feedback's sign, 0 */
  LE_IFX_CHO_OFFSET,       /* Vibrato's right side, 0..180 degrees, 0 */
  LE_IFX_CHO_LOW_CUT,      /* 0 */
  LE_IFX_CHO_LOW_CUT_FREQ, /* 20..2000 Hz, 50 */
  LE_IFX_CHO_WIDTH,        /* not in Vibrato, 0..2, 1 */
  LE_IFX_CHO_WARMTH,       /* 0..1, 0 */
  LE_IFX_CHO_OUTPUT,       /* the wet sound's gain, 0..2, 1 */
  LE_IFX_CHO_DRY_WET,      /* not in Vibrato, 0..1, 0.5 */
  LE_IFX_CHO_PARAMS
} le_ifx_chorus_param;

/* LE_INST_FX_PHASER's parameters: each one's range, then its default. */
typedef enum le_ifx_phaser_param {
  LE_IFX_PHA_ON = 0,
  LE_IFX_PHA_AMOUNT,       /* of the oscillators, 0..1, 1 */
  LE_IFX_PHA_WAVE,         /* the first one's: 0 Sine, 1 Triangle, 2 Triangle
                              Analog, 3 Triangle 8, 4 Triangle 16, 5 Saw Up,
                              6 Saw Down, 7 Rectangle, 8 Random, 9 Random S&H;
                              1 */
  LE_IFX_PHA_RATE,         /* 0.01..40 Hz, 0.2 */
  LE_IFX_PHA_RATE_2,       /* the second one's, a triangle */
  LE_IFX_PHA_SYNC,         /* to the tempo, 1 */
  LE_IFX_PHA_SYNC_2,       /* 1 */
  LE_IFX_PHA_SYNCED,       /* 0..21 for 8, 6, 4, 3, 2, 3/2, 1, 3/4, 1/2, 3/8,
                              1/3, 5/16, 1/4, 3/16, 1/6, 1/8, 1/12, 1/16,
                              1/24, 1/32, 1/48 and 1/64 of a bar, 4 */
  LE_IFX_PHA_SYNCED_2,     /* 4 */
  LE_IFX_PHA_PHASE,        /* the right side's, 0..360 degrees, 180 */
  LE_IFX_PHA_SPIN_ON,      /* the right side runs faster instead, 0 */
  LE_IFX_PHA_SPIN,         /* by this much, 0..0.5, 0 */
  LE_IFX_PHA_DUTY,         /* bends the first oscillator, -1..1, 0 */
  LE_IFX_PHA_LFO_BLEND,    /* the first to the second, 0..1, 0 */
  LE_IFX_PHA_ENV_ON,       /* the follower, 1 */
  LE_IFX_PHA_ENV_AMOUNT,   /* -1..1, 0 */
  LE_IFX_PHA_ENV_ATTACK,   /* 0.0001..0.03 s, 0.006 */
  LE_IFX_PHA_ENV_RELEASE,  /* 0.0001..0.4 s, 0.2 */
  LE_IFX_PHA_MODE,         /* 0 Phaser, 1 Flanger, 2 Doubler; 0 */
  LE_IFX_PHA_STAGES,       /* Phaser's notches, 1..42, 4 */
  LE_IFX_PHA_FLANGER_TIME, /* 0.0001..0.02 s, 0.0025 */
  LE_IFX_PHA_DOUBLER_TIME, /* 0.02..0.15 s, 0.08 */
  LE_IFX_PHA_MOD_BLEND,    /* Phaser's frequency to its spread, 0..1, 0 */
  LE_IFX_PHA_FREQ,         /* Phaser's, 70..18500 Hz, 1000 */
  LE_IFX_PHA_SPREAD,       /* Phaser's, 0..1, 0.5 */
  LE_IFX_PHA_FEEDBACK,     /* 0..0.99, 0 */
  LE_IFX_PHA_WARMTH,       /* 0..1, 0 */
  LE_IFX_PHA_SAFE_BASS,    /* 5..3000 Hz, 100 */
  LE_IFX_PHA_INVERT,       /* the effect's sign, 0 */
  LE_IFX_PHA_OUTPUT,       /* the wet sound's gain, 0..2, 1 */
  LE_IFX_PHA_DRY_WET,      /* 0..1, 1 */
  LE_IFX_PHA_PARAMS
} le_ifx_phaser_param;

/* LE_INST_FX_LIMITER's parameters: each one's range, then its default. It
 * plays 64 to 262 frames late up to 80 kHz, with its look-ahead. */
typedef enum le_ifx_limiter_param {
  LE_IFX_LIM_ON = 0,
  LE_IFX_LIM_GAIN,          /* the input's, -24..24 dB, 0 */
  LE_IFX_LIM_CEILING,       /* without Maximize, -24..0 dB, -0.3 */
  LE_IFX_LIM_RELEASE,       /* 0.01..3000 ms, 100 */
  LE_IFX_LIM_AUTO_RELEASE,  /* 0 */
  LE_IFX_LIM_LINK,          /* of left and right, 0..1, 1 */
  LE_IFX_LIM_LINK_MID_SIDE, /* of middle and sides, 0..1, 0 */
  LE_IFX_LIM_LOOKAHEAD,     /* 0..2 for 64, 128 and 256 frames, 0 */
  LE_IFX_LIM_ROUTING,       /* 0 left and right, 1 middle and sides; 0 */
  LE_IFX_LIM_MODE,          /* 0 Standard, 1 Soft Clip, 2 True Peak; 0 */
  LE_IFX_LIM_MAXIMIZE,      /* 0 */
  LE_IFX_LIM_THRESHOLD,     /* Maximize's, -24..0 dB, -0.3 */
  LE_IFX_LIM_OUTPUT,        /* Maximize's, -24..0 dB, 0 */
  LE_IFX_LIM_LEGACY,        /* the release of older versions, 0 */
  LE_IFX_LIM_PARAMS
} le_ifx_limiter_param;

/* One band's settings in LE_INST_FX_EQ_EIGHT. */
typedef enum le_ifx_eq_eight_band_param {
  LE_IFX_EQ8_BAND_ON = 0,
  LE_IFX_EQ8_BAND_TYPE, /* 0 low cut 48 dB, 1 low cut 12 dB, 2 low shelf, 3 bell,
                           4 notch, 5 high shelf, 6 high cut 12 dB, 7 high cut
                           48 dB */
  LE_IFX_EQ8_BAND_FREQ, /* 10..22000 Hz */
  LE_IFX_EQ8_BAND_GAIN, /* -15..15 dB, 0 */
  LE_IFX_EQ8_BAND_Q,    /* 0.1..18, 0.7071 */
  LE_IFX_EQ8_BAND_PARAMS
} le_ifx_eq_eight_band_param;

/* LE_INST_FX_EQ_EIGHT's parameters: each one's range, then its default. Each
 * of the eight bands has two settings, one after the other: the first for
 * left and right, for left or for the middle, the second for right or for
 * the sides. With OVERSAMPLE it plays 16 frames late below 88.2 kHz. */
typedef enum le_ifx_eq_eight_param {
  LE_IFX_EQ8_ON = 0,
  LE_IFX_EQ8_OVERSAMPLE,       /* 0; nothing from 88.2 kHz up */
  LE_IFX_EQ8_CHANNELS,         /* 0 left and right, 1 each of them, 2 middle
                                  and sides; 0 */
  LE_IFX_EQ8_GAIN,             /* -12..12 dB, 0 */
  LE_IFX_EQ8_SCALE,            /* of the bands' gains, -2..2, 1 */
  LE_IFX_EQ8_ADAPTIVE,         /* a bell narrows as its gain grows, 1 */
  LE_IFX_EQ8_ADAPTIVE_FACTOR,  /* how much a dB, 0.5..2, 1.12 */
  LE_IFX_EQ8_ADAPTIVE_SHELVES, /* so do the shelves, 0 */
  LE_IFX_EQ8_OLD_SHELVES,      /* the shelves of older versions, 0 */
  LE_IFX_EQ8_BANDS,            /* band 1's first setting, and on from it */
  LE_IFX_EQ8_PARAMS = LE_IFX_EQ8_BANDS + 8 * 2 * LE_IFX_EQ8_BAND_PARAMS
} le_ifx_eq_eight_param;

/* LE_INST_FX_UTILITY's parameters: each one's range, then its default. */
typedef enum le_ifx_utility_param {
  LE_IFX_UTL_ON = 0,
  LE_IFX_UTL_INVERT_LEFT,  /* 0 */
  LE_IFX_UTL_INVERT_RIGHT, /* 0 */
  LE_IFX_UTL_CHANNELS,     /* 0 left, 1 both, 2 right, 3 swapped; 1 */
  LE_IFX_UTL_WIDTH,        /* 0..4, 1 */
  LE_IFX_UTL_MID_SIDE,     /* 0 middle, 1 both, 2 sides; 1 */
  LE_IFX_UTL_MID_SIDE_ON,  /* MID_SIDE plays instead of WIDTH, 0 */
  LE_IFX_UTL_MONO,         /* 0 */
  LE_IFX_UTL_BASS_MONO,    /* 0 */
  LE_IFX_UTL_BASS_FREQ,    /* 50..500 Hz, 120 */
  LE_IFX_UTL_BASS_HEAR,    /* only what is below it plays, 0 */
  LE_IFX_UTL_BALANCE,      /* -1..1, 0 */
  LE_IFX_UTL_GAIN,         /* 0..56.23, 1 */
  LE_IFX_UTL_OLD_GAIN,     /* with OLD, -35..35 dB, 0 */
  LE_IFX_UTL_MUTE,         /* 0 */
  LE_IFX_UTL_DC,           /* takes out what does not move, 0 */
  LE_IFX_UTL_OLD,          /* the laws of older versions, 0 */
  LE_IFX_UTL_PARAMS
} le_ifx_utility_param;

/* LE_INST_FX_COMPRESSOR's parameters: each one's range, then its default. It
 * plays as late as it looks ahead. */
typedef enum le_ifx_compressor_param {
  LE_IFX_CMP_ON = 0,
  LE_IFX_CMP_THRESHOLD,   /* a gain, 0.000316..1.995, 1 */
  LE_IFX_CMP_RATIO,       /* from 1, over 100 a limiter, 4 */
  LE_IFX_CMP_EXPANSION,   /* Expand's ratio, 1..2, 1.15 */
  LE_IFX_CMP_ATTACK,      /* 0.01..1000 ms, 1 */
  LE_IFX_CMP_RELEASE,     /* 1..3000 ms, 30 */
  LE_IFX_CMP_AUTO,        /* the release by the sound, 0 */
  LE_IFX_CMP_GAIN,        /* -36..36 dB, 0 */
  LE_IFX_CMP_MAKEUP,      /* 0 */
  LE_IFX_CMP_DRY_WET,     /* 0..1, 1 */
  LE_IFX_CMP_MODEL,       /* 0 Peak, 1 RMS, 2 Expand; 0 */
  LE_IFX_CMP_FEEDBACK,    /* 2: no look-ahead; 0 */
  LE_IFX_CMP_LOG,         /* the envelope is of the gain in dB, 1; 0: of the level */
  LE_IFX_CMP_KNEE,        /* half its width, 0..18 dB, 6 */
  LE_IFX_CMP_LOOKAHEAD,   /* 0..2 for 0, 1 and 10 ms, 0 */
  LE_IFX_CMP_LISTEN,      /* what the detector hears plays, 0 */
  LE_IFX_CMP_EQ_ON,       /* the detector's filter, 0 */
  LE_IFX_CMP_EQ_MODE,     /* 0 low shelf, 1 bell, 2 high shelf, 3 low-pass,
                             4 band-pass, 5 high-pass; 5 */
  LE_IFX_CMP_EQ_FREQ,     /* 30..15000 Hz, 80 */
  LE_IFX_CMP_EQ_Q,        /* 0.1..12, 0.7071 */
  LE_IFX_CMP_EQ_GAIN,     /* -15..15 dB, 0 */
  LE_IFX_CMP_AUTO_FAST,   /* AUTO's times, 0.01..3000 ms: 8 */
  LE_IFX_CMP_AUTO_SLOW,   /* 250 */
  LE_IFX_CMP_AUTO_SHORT,  /* 15 */
  LE_IFX_CMP_AUTO_LONG,   /* 1500 */
  LE_IFX_CMP_AUTO_SMOOTH, /* 10 */
  LE_IFX_CMP_PARAMS
} le_ifx_compressor_param;

/* LE_INST_FX_DRUM_BUSS's parameters: each one's range, then its default. */
typedef enum le_ifx_drum_buss_param {
  LE_IFX_DB_ON = 0,
  LE_IFX_DB_COMPRESS,   /* 0 */
  LE_IFX_DB_DRIVE,      /* 0..1, 0.2 */
  LE_IFX_DB_TYPE,       /* 0 Soft, 1 Medium, 2 Hard; 0 */
  LE_IFX_DB_CRUNCH,     /* 0..1, 0 */
  LE_IFX_DB_DAMP,       /* 500..20000 Hz, 9200 */
  LE_IFX_DB_TRANSIENTS, /* -1..1, 0 */
  LE_IFX_DB_BOOM_FREQ,  /* 30..90 Hz, 50 */
  LE_IFX_DB_BOOM,       /* 0..1, 0 */
  LE_IFX_DB_BOOM_DECAY, /* 0..1, 1 */
  LE_IFX_DB_BOOM_HEAR,  /* only the low end plays, 0 */
  LE_IFX_DB_TRIM,       /* the input's gain, 0.000316..1, 1 */
  LE_IFX_DB_OUTPUT,     /* the output's gain, 0.01..1.41, 1 */
  LE_IFX_DB_DRY_WET,    /* 0..1, 1 */
  LE_IFX_DB_PARAMS
} le_ifx_drum_buss_param;

/* LE_INST_FX_ECHO's parameters: each one's range, then its default. */
typedef enum le_ifx_echo_param {
  LE_IFX_ECHO_ON = 0,
  LE_IFX_ECHO_SYNC_L, /* the left follows the tempo, 1 */
  LE_IFX_ECHO_SYNC_R, /* 1 */
  LE_IFX_ECHO_TIME_L, /* 0.001..2.5 s, 0.375 */
  LE_IFX_ECHO_TIME_R, /* 0.375 */
  LE_IFX_ECHO_DIVISION_L, /* -6..0 for 1/64..1 bar, -3 */
  LE_IFX_ECHO_DIVISION_R, /* -3 */
  LE_IFX_ECHO_SIXTEENTHS_L, /* 1..16, 3 */
  LE_IFX_ECHO_SIXTEENTHS_R, /* 3 */
  LE_IFX_ECHO_NOTE_L, /* 0 straight, 1 triplet, 2 dotted, 3 sixteenths; 0 */
  LE_IFX_ECHO_NOTE_R, /* 0 */
  LE_IFX_ECHO_OFFSET_L, /* -0.33..0.33 of the time, 0 */
  LE_IFX_ECHO_OFFSET_R, /* 0 */
  LE_IFX_ECHO_LINK, /* the right takes the left's time, 1 */
  LE_IFX_ECHO_REPITCH, /* a new time glides, 1; 0: fades in */
  LE_IFX_ECHO_GLIDE, /* 0.01..1 s, 0.4 */
  LE_IFX_ECHO_FEEDBACK, /* 0..1.5, 0.5 */
  LE_IFX_ECHO_INVERT, /* 0 */
  LE_IFX_ECHO_CHANNELS, /* 0 stereo, 1 ping pong, 2 mid/side; 0 */
  LE_IFX_ECHO_INPUT, /* -40..40 dB, 0 */
  LE_IFX_ECHO_OUTPUT, /* a gain, 0..4, 1 */
  LE_IFX_ECHO_CLIP_DRY, /* the gains and the saturator reach the dry sound, 0 */
  LE_IFX_ECHO_GATE_ON, /* 0 */
  LE_IFX_ECHO_GATE_THRESHOLD, /* -60..0 dB, 0 */
  LE_IFX_ECHO_GATE_RELEASE, /* 0.0001..3 s, 0.05 */
  LE_IFX_ECHO_DUCK_ON, /* 0 */
  LE_IFX_ECHO_DUCK_THRESHOLD, /* -60..0 dB, 0 */
  LE_IFX_ECHO_DUCK_RELEASE, /* 0.02..1.5 s, 0.1 */
  LE_IFX_ECHO_FILTER_ON, /* 1 */
  LE_IFX_ECHO_HIGH_PASS, /* 20..20000 Hz, 50 */
  LE_IFX_ECHO_HIGH_PASS_RES, /* 0..0.3, 0 */
  LE_IFX_ECHO_LOW_PASS, /* 20..20000 Hz, 5000 */
  LE_IFX_ECHO_LOW_PASS_RES, /* 0..0.3, 0 */
  LE_IFX_ECHO_MOD_WAVE, /* 0 sine, 1 triangle, 2 up, 3 down, 4 square, 5 random; 0 */
  LE_IFX_ECHO_MOD_FREQ, /* 0.01..40 Hz, 2 */
  LE_IFX_ECHO_MOD_SYNC, /* 1 */
  LE_IFX_ECHO_MOD_RATE, /* 0..21 for 8 bars..1/64, 12 */
  LE_IFX_ECHO_MOD_PHASE, /* the right's, 0..180 degrees, 90 */
  LE_IFX_ECHO_MOD_ENVELOPE, /* 0..1, 0 */
  LE_IFX_ECHO_MOD_TIME, /* 0..1, 0 */
  LE_IFX_ECHO_MOD_TIMES_FOUR, /* 0 */
  LE_IFX_ECHO_MOD_FILTER, /* 0..1, 0 */
  LE_IFX_ECHO_REVERB, /* 0..1, 0 */
  LE_IFX_ECHO_REVERB_DECAY, /* 0..1, 0.5 */
  LE_IFX_ECHO_REVERB_PLACE, /* 0 before the delay, 1 after it, 2 in its loop; 0 */
  LE_IFX_ECHO_NOISE_ON, /* 0 */
  LE_IFX_ECHO_NOISE, /* 0..1, 0 */
  LE_IFX_ECHO_NOISE_TYPE, /* 0..1, 0 */
  LE_IFX_ECHO_WOBBLE_ON, /* 0 */
  LE_IFX_ECHO_WOBBLE, /* 0..1, 0 */
  LE_IFX_ECHO_WOBBLE_TYPE, /* 0..1, 0 */
  LE_IFX_ECHO_WIDTH, /* 0..2, 1 */
  LE_IFX_ECHO_DRY_WET, /* 0..1, 0.7 */
  LE_IFX_ECHO_DRY_WET_MODE, /* 0 a straight fade, 1 as loud all the way; 0 */
  LE_IFX_ECHO_PARAMS
} le_ifx_echo_param;

/* LE_INST_FX_REDUX's parameters: each one's range, then its default. */
typedef enum le_ifx_redux_param {
  LE_IFX_RDX_ON = 0,
  LE_IFX_RDX_RATE, /* 20..40000 Hz, 40000 */
  LE_IFX_RDX_JITTER, /* 0..1 of the clock's cycle, 0 */
  LE_IFX_RDX_BITS, /* 1..16, 16 */
  LE_IFX_RDX_SHAPE, /* 0..1, even levels to crowded round silence; 0 */
  LE_IFX_RDX_DC_SHIFT, /* no level at silence, 0 */
  LE_IFX_RDX_PRE, /* 0 */
  LE_IFX_RDX_POST, /* 0 */
  LE_IFX_RDX_POST_OCTAVES, /* -4..4 from half the clock's rate, 0 */
  LE_IFX_RDX_ECO, /* bare steps, 0 */
  LE_IFX_RDX_DRY_WET, /* 0..1, 1 */
  LE_IFX_RDX_PARAMS
} le_ifx_redux_param;

/* LE_INST_FX_GLUE's parameters: each one's range, then its default. */
typedef enum le_ifx_glue_param {
  LE_IFX_GLU_ON = 0,
  LE_IFX_GLU_THRESHOLD, /* -40..0 dB, 0 */
  LE_IFX_GLU_RANGE, /* 0..70 dB, the most it turns down; 70 */
  LE_IFX_GLU_MAKEUP, /* 0..20 dB, 0 */
  LE_IFX_GLU_ATTACK, /* 0..6 for 0.01, 0.1, 0.3, 1, 3, 10, 30 ms; 3 */
  LE_IFX_GLU_RATIO, /* 0..2 for 2:1, 4:1, 10:1; 1 */
  LE_IFX_GLU_RELEASE, /* 0..6 for 0.1, 0.2, 0.4, 0.6, 0.8, 1.2 s, auto; 3 */
  LE_IFX_GLU_DRY_WET, /* 0..1, 1 */
  LE_IFX_GLU_CLIP, /* a soft clip after it, 0 */
  LE_IFX_GLU_OVERSAMPLE, /* 0 */
  LE_IFX_GLU_LISTEN, /* what the detector hears, 0 */
  LE_IFX_GLU_EQ_ON, /* 0 */
  LE_IFX_GLU_EQ_MODE, /* 0 low shelf, 1 bell, 2 high shelf, 3 low, 4 band, 5 high pass; 5 */
  LE_IFX_GLU_EQ_FREQ, /* 30..15000 Hz, 200 */
  LE_IFX_GLU_EQ_Q, /* 0.1..12, 0.71 */
  LE_IFX_GLU_EQ_GAIN, /* -15..15 dB, 0 */
  LE_IFX_GLU_PARAMS
} le_ifx_glue_param;

/* LE_INST_FX_EQ_THREE's parameters: each one's range, then its default. */
typedef enum le_ifx_eq_three_param {
  LE_IFX_EQ3_ON = 0,
  LE_IFX_EQ3_LOW, /* a gain, 0..2, 1 */
  LE_IFX_EQ3_MID, /* 1 */
  LE_IFX_EQ3_HIGH, /* 1 */
  LE_IFX_EQ3_FREQ_LOW, /* 50..5000 Hz, 250 */
  LE_IFX_EQ3_FREQ_HIGH, /* 200..18000 Hz, 2500 */
  LE_IFX_EQ3_LOW_ON, /* 1 */
  LE_IFX_EQ3_MID_ON, /* 1 */
  LE_IFX_EQ3_HIGH_ON, /* 1 */
  LE_IFX_EQ3_SLOPE, /* 0 for 24 dB an octave, 1 for 48; 1 */
  LE_IFX_EQ3_PARAMS
} le_ifx_eq_three_param;

/* LE_INST_FX_HYBRID's parameters. It plays an impulse response, handed over
 * with the strip (le_inst_fx_sound); without one that half is silent. The
 * response takes LE_IFX_HYBRID_IR_* as they are then, and keeps its shape
 * until the next strip. */
typedef enum le_ifx_hybrid_param {
  LE_IFX_HYBRID_ON, /* 0/1; 1 */
  LE_IFX_HYBRID_PRE_DELAY_SYNC, /* 0/1: the pre-delay in sixteenths; 0 */
  LE_IFX_HYBRID_PRE_DELAY, /* seconds, 0..4; 0.01 */
  LE_IFX_HYBRID_PRE_DELAY_SIXTEENTHS, /* 0..16; 2 */
  LE_IFX_HYBRID_FEEDBACK, /* 0..0.95; 0 */
  LE_IFX_HYBRID_FEEDBACK_SYNCED, /* the same while synced; 0 */
  LE_IFX_HYBRID_IR_SHAPED, /* 0/1: the next three shape the response; 1 */
  LE_IFX_HYBRID_IR_ATTACK, /* seconds, 0..3; 0 */
  LE_IFX_HYBRID_IR_DECAY, /* seconds, 0.02..20; 20 */
  LE_IFX_HYBRID_IR_SIZE, /* 0.2..5 times as long; 1 */
  LE_IFX_HYBRID_TYPE, /* the reverb: 0 Dark Hall, 1 Quartz, 2 Shimmer, 3 Tides, 4 Prism; 0 */
  LE_IFX_HYBRID_DELAY, /* the reverb's own delay, seconds, 0..1; 0 */
  LE_IFX_HYBRID_FREEZE, /* 0/1; 0 */
  LE_IFX_HYBRID_FREEZE_IN, /* 0/1: a frozen reverb takes input; 0 */
  LE_IFX_HYBRID_DECAY, /* seconds, 0.1..60; 3.5 */
  LE_IFX_HYBRID_SIZE, /* 0..1; 0.5 */
  LE_IFX_HYBRID_DAMPING, /* 0..1; 0.5 */
  LE_IFX_HYBRID_DIFFUSION, /* 0..1; 1 */
  LE_IFX_HYBRID_MODULATION, /* 0..1; 0.5 */
  LE_IFX_HYBRID_SHAPE, /* 0..1; 0.5 */
  LE_IFX_HYBRID_BASS_MULTIPLIER, /* the bass's decay, 0.25..4 times; 1 */
  LE_IFX_HYBRID_BASS_CROSSOVER, /* Hz, 80..1000; 440 */
  LE_IFX_HYBRID_SHIMMER, /* 0..1; 0.5 */
  LE_IFX_HYBRID_PITCH_SHIFT, /* semitones, -12..12; 12 */
  LE_IFX_HYBRID_TIDES_AMOUNT, /* 0..1; 0.5 */
  LE_IFX_HYBRID_TIDES_RATE, /* 0..29, slow to fast; 22 */
  LE_IFX_HYBRID_TIDES_WAVEFORM, /* noise at 0, a sine at 0.5, a square at 1; 0.5 */
  LE_IFX_HYBRID_TIDES_PHASE_OFFSET, /* degrees, 0..180; 90 */
  LE_IFX_HYBRID_LOW_DAMPING, /* 0..1; 0.5 */
  LE_IFX_HYBRID_DISTANCE, /* 0..1; 0.5 */
  LE_IFX_HYBRID_HIGH_MULTIPLIER, /* Prism's highs' decay, 0.1..5 times; 1 */
  LE_IFX_HYBRID_LOW_MULTIPLIER, /* and its lows'; 1 */
  LE_IFX_HYBRID_CROSSOVER, /* between them, Hz, 400..5500; 800 */
  LE_IFX_HYBRID_EQ_ON, /* 0/1; 1 */
  LE_IFX_HYBRID_EQ_PRE, /* 0/1: the EQ before the reverb; 0 */
  LE_IFX_HYBRID_LOW_TYPE, /* 0 a cut, 1 a shelf; 0 */
  LE_IFX_HYBRID_LOW_FREQUENCY, /* Hz, 20..20000; 80 */
  LE_IFX_HYBRID_LOW_GAIN, /* a gain, 0.25..4; 1 */
  LE_IFX_HYBRID_LOW_SLOPE, /* 0..9, a cut of 1 to 16 poles; 1 */
  LE_IFX_HYBRID_PEAK1_FREQUENCY, /* Hz; 700 */
  LE_IFX_HYBRID_PEAK1_GAIN, /* 0.25..4; 1 */
  LE_IFX_HYBRID_PEAK1_Q, /* 0.1..4; 0.707 */
  LE_IFX_HYBRID_PEAK2_FREQUENCY, /* Hz; 1500 */
  LE_IFX_HYBRID_PEAK2_GAIN, /* 0.25..4; 1 */
  LE_IFX_HYBRID_PEAK2_Q, /* 0.1..4; 0.707 */
  LE_IFX_HYBRID_HIGH_TYPE, /* 0 a cut, 1 a shelf; 1 */
  LE_IFX_HYBRID_HIGH_FREQUENCY, /* Hz; 5000 */
  LE_IFX_HYBRID_HIGH_GAIN, /* 0.25..4; 1 */
  LE_IFX_HYBRID_HIGH_SLOPE, /* 0..9; 4 */
  LE_IFX_HYBRID_SEND, /* 0..1; 1 */
  LE_IFX_HYBRID_ROUTING, /* 0 the response into the reverb, 1 side by side, 2 the reverb alone, 3 the response alone; 1 */
  LE_IFX_HYBRID_BLEND, /* the response at 0, the reverb at 1; 0.5 */
  LE_IFX_HYBRID_VINTAGE, /* 0 off, 1..4 older and older converters; 0 */
  LE_IFX_HYBRID_STEREO_WIDTH, /* 0..2; 1 */
  LE_IFX_HYBRID_BASS_MONO, /* 0/1: below 180 Hz; 0 */
  LE_IFX_HYBRID_DRY_WET, /* 0..1; 0.5 */
  LE_IFX_HYBRID_PARAMS
} le_ifx_hybrid_param;

/* LE_INST_FX_OVERDRIVE's parameters: each one's range, then its default. */
typedef enum le_ifx_overdrive_param {
  LE_IFX_OVD_ON = 0,
  LE_IFX_OVD_FREQUENCY, /* 50..20000 Hz, 1250 */
  LE_IFX_OVD_WIDTH,     /* 0.5..9 octaves, 6.5 */
  LE_IFX_OVD_DRIVE,     /* 0..100, up to 36 dB; 50 */
  LE_IFX_OVD_DRY_WET,   /* 0..100, 50 */
  LE_IFX_OVD_TONE,      /* 0..100, 50 */
  LE_IFX_OVD_DYNAMICS,  /* 0..1, 0.5 */
  LE_IFX_OVD_PARAMS
} le_ifx_overdrive_param;

/* LE_INST_FX_PEDAL's parameters: each one's range, then its default. */
typedef enum le_ifx_pedal_param {
  LE_IFX_PED_ON = 0,
  LE_IFX_PED_TYPE,          /* 0 overdrive, 1 distortion, 2 fuzz; 0 */
  LE_IFX_PED_GAIN,          /* 0..1, 0 */
  LE_IFX_PED_OUTPUT,        /* -20..20 dB, 0 */
  LE_IFX_PED_BASS,          /* -1..1, 0 */
  LE_IFX_PED_MID,           /* -1..1, 0 */
  LE_IFX_PED_TREBLE,        /* -1..1, 0 */
  LE_IFX_PED_MID_FREQUENCY, /* 0 low, 1 middle, 2 high; 1 */
  LE_IFX_PED_SUB,           /* 0 */
  LE_IFX_PED_DRY_WET,       /* 0..1, 1 */
  LE_IFX_PED_OVERSAMPLE,    /* 0 */
  LE_IFX_PED_PARAMS
} le_ifx_pedal_param;

/* LE_INST_FX_OLD_CHORUS's parameters: each one's range, then its default. */
typedef enum le_ifx_old_chorus_param {
  LE_IFX_OCH_ON = 0,
  LE_IFX_OCH_DELAY_1,      /* 0.01..20 ms, 3 */
  LE_IFX_OCH_HIGH_PASS,    /* before delay 1, 20..15000 Hz, 1000 */
  LE_IFX_OCH_DELAY_2,      /* 0.01..20 ms, 7 */
  LE_IFX_OCH_MODE_2,       /* 0 off, 1 still, 2 moving; 2 */
  LE_IFX_OCH_LINK,         /* delay 2 as long as delay 1, 0 */
  LE_IFX_OCH_AMOUNT,       /* 0..6.5 ms, 1.9 */
  LE_IFX_OCH_RATE,         /* 0.03..10 Hz, 1.01 */
  LE_IFX_OCH_TIMES_20,     /* 0 */
  LE_IFX_OCH_FEEDBACK,     /* 0..0.95, 0 */
  LE_IFX_OCH_POSITIVE,     /* 1 */
  LE_IFX_OCH_DRY_WET,      /* 0..1, 0.5 */
  LE_IFX_OCH_HIGH_QUALITY, /* 1 */
  LE_IFX_OCH_PARAMS
} le_ifx_old_chorus_param;

/* LE_INST_FX_AUTO_PAN's parameters: each one's range, then its default. */
typedef enum le_ifx_auto_pan_param {
  LE_IFX_APN_ON = 0,
  LE_IFX_APN_WAVE,    /* 0 sine, 1 triangle, 2 saw down, 3 random; 0 */
  LE_IFX_APN_RATE,    /* 0.05..90 Hz, 1 */
  LE_IFX_APN_SYNC,    /* 0 */
  LE_IFX_APN_BEATS,   /* 0..21, from 1/64 to 8 bars; 4 */
  LE_IFX_APN_SPIN_ON, /* 0 */
  LE_IFX_APN_SPIN,    /* 0..0.5, 0 */
  LE_IFX_APN_PHASE,   /* the right ahead, 0..360 degrees, 180 */
  LE_IFX_APN_OFFSET,  /* while synced, 0..360 degrees, 0 */
  LE_IFX_APN_LFO_ON,  /* 1 */
  LE_IFX_APN_WIDTH,   /* the random wave's, 0..1, 0.5 */
  LE_IFX_APN_AMOUNT,  /* 0..1, 0 */
  LE_IFX_APN_INVERT,  /* 0 */
  LE_IFX_APN_SHAPE,   /* 0..1, to a square; 0 */
  LE_IFX_APN_PARAMS
} le_ifx_auto_pan_param;

/* LE_INST_FX_SHIFTER's parameters: each one's range, then its default. */
typedef enum le_ifx_shifter_param {
  LE_IFX_SHF_ON = 0,
  LE_IFX_SHF_MODE,         /* 0 pitch, 1 frequency, 2 ring; 0 */
  LE_IFX_SHF_DRY_WET,      /* 0..1, 1 */
  LE_IFX_SHF_TONE,         /* 300..22000 Hz, at the top off; 22000 */
  LE_IFX_SHF_WIDE,         /* the right's fine turned over, 0 */
  LE_IFX_SHF_PITCH_COARSE, /* -24..24 semitones, 0 */
  LE_IFX_SHF_PITCH_FINE,   /* -1..1 semitones, 0 */
  LE_IFX_SHF_WINDOW,       /* 0.01..0.35 s, 0.08 */
  LE_IFX_SHF_SHIFT_COARSE, /* -10000..10000 Hz, 0 */
  LE_IFX_SHF_RING_COARSE,  /* 1..10000 Hz, 1000 */
  LE_IFX_SHF_SHIFT_FINE,   /* -500..500 Hz, 0 */
  LE_IFX_SHF_DRIVE_ON,     /* 0 */
  LE_IFX_SHF_DRIVE,        /* 0..24 dB, 0 */
  LE_IFX_SHF_LFO_HZ,       /* 0..5000 Hz, 0 */
  LE_IFX_SHF_LFO_PITCH,    /* 0..24 semitones, 0 */
  LE_IFX_SHF_LFO_WAVE,     /* 0..9: sine, triangle, rounder, in 8 and 16 steps,
                              saw up, saw down, square, random, held random;
                              0 */
  LE_IFX_SHF_LFO_SYNC,     /* 0 */
  LE_IFX_SHF_LFO_RATE,     /* 0.01..50 Hz, 0.5 */
  LE_IFX_SHF_LFO_BEATS,    /* 0..21, from 8 bars to 1/64; 12 */
  LE_IFX_SHF_SPIN_ON,      /* 0 */
  LE_IFX_SHF_PHASE,        /* 0..360 degrees, 180 */
  LE_IFX_SHF_SPIN,         /* 0..0.5, 0 */
  LE_IFX_SHF_LFO_OFFSET,   /* while synced, 0..360 degrees, 0 */
  LE_IFX_SHF_RANDOM_WIDTH, /* 0..1, 0 */
  LE_IFX_SHF_DUTY,         /* -1..1, 0 */
  LE_IFX_SHF_FOLLOW_ON,    /* 0 */
  LE_IFX_SHF_ATTACK,       /* 0.0001..0.03 s, 0.006 */
  LE_IFX_SHF_RELEASE,      /* 0.0001..0.4 s, 0.2 */
  LE_IFX_SHF_FOLLOW_HZ,    /* -5000..5000 Hz, 0 */
  LE_IFX_SHF_FOLLOW_PITCH, /* -24..24 semitones, 0 */
  LE_IFX_SHF_DELAY_ON,     /* 0 */
  LE_IFX_SHF_DELAY_SYNC,   /* 1 */
  LE_IFX_SHF_DELAY_TIME,   /* 0.01..8 s, 0.25 */
  LE_IFX_SHF_DELAY_BEATS,  /* 0..21, from 1/64 to 8 bars; 9 */
  LE_IFX_SHF_FEEDBACK,     /* 0..1.5, 0 */
  LE_IFX_SHF_PARAMS
} le_ifx_shifter_param;

/* LE_INST_FX_AUTO_FILTER's parameters: each one's range, then its default. */
typedef enum le_ifx_auto_filter_param {
  LE_IFX_AFL_ON = 0,
  LE_IFX_AFL_TYPE,           /* 0 low-pass, 1 high-pass, 2 band-pass, 3 notch,
                                4 morph, 5 DJ, 6 comb, 7 resampling, 8 notch
                                and low-pass, 9 vowel; 0 */
  LE_IFX_AFL_STEEP,          /* 24 dB an octave, not 12; 1 */
  LE_IFX_AFL_MORPH_SLOPE,    /* the plain morph's: 6, 12, 24 or 48 dB, 0..3; 2 */
  LE_IFX_AFL_CIRCUIT,        /* of types 0..4: 0 SVF, 1 DFM, 2 MS2, 3 PRD, 4 as
                                0; 0 */
  LE_IFX_AFL_FREQUENCY,      /* 20..20000 Hz, 10000 */
  LE_IFX_AFL_RESONANCE,      /* 0..1, 0 */
  LE_IFX_AFL_MORPH,          /* 0..1, 0 */
  LE_IFX_AFL_DRIVE,          /* 0..1, up to 36 dB; 0 */
  LE_IFX_AFL_DJ_CONTROL,     /* -1..1, 0 */
  LE_IFX_AFL_PITCH,          /* the vowel's, -36..36 semitones, 0 */
  LE_IFX_AFL_FORMANT,        /* from a to u, 0..1, 0 */
  LE_IFX_AFL_LFO_AMOUNT,     /* 0..1, eight octaves; 0 */
  LE_IFX_AFL_LFO_WAVE,       /* 0..7: sine, triangle, saw, square, ramp up,
                                ramp down, wander, random; 0 */
  LE_IFX_AFL_LFO_TIME,       /* 0 Hz, 1 seconds, 2 synced, 3 triplet, 4 dotted,
                                5 sixteenths; 0 */
  LE_IFX_AFL_LFO_HZ,         /* 0.1..60, 1 */
  LE_IFX_AFL_LFO_SECONDS,    /* 0.1..200, 1 */
  LE_IFX_AFL_LFO_BEATS,      /* 0..21, from 8 bars to 1/64; 4 */
  LE_IFX_AFL_LFO_SIXTEENTHS, /* 1..64, 16 */
  LE_IFX_AFL_LFO_PHASE,      /* the right ahead, 0..360 degrees, 0 */
  LE_IFX_AFL_LFO_OFFSET,     /* while synced, 0..360 degrees, 0 */
  LE_IFX_AFL_LFO_SPIN_ON,    /* 0 */
  LE_IFX_AFL_LFO_SPIN,       /* 0..0.5, 0 */
  LE_IFX_AFL_LFO_BEND,       /* -1..1, 0 */
  LE_IFX_AFL_LFO_SMOOTH,     /* the random wave's, 0..1, 0 */
  LE_IFX_AFL_LFO_QUANTIZE,   /* 0 off, 1 steps a cycle, 2 a grid; 0 */
  LE_IFX_AFL_LFO_STEPS,      /* 2..64, 8 */
  LE_IFX_AFL_LFO_GRID,       /* -6..0, powers of 2 of a whole note; -4 */
  LE_IFX_AFL_ENV_AMOUNT,     /* -1..1, eight octaves; 0 */
  LE_IFX_AFL_ATTACK,         /* 0..0.1 s, 0.001 */
  LE_IFX_AFL_HOLD,           /* 1 */
  LE_IFX_AFL_RELEASE,        /* 0..3 s, 0.25 */
  LE_IFX_AFL_ENV_HELD,       /* in steps, 0 */
  LE_IFX_AFL_ENV_GRID,       /* -6..0, as LFO_GRID; -4 */
  LE_IFX_AFL_KEY_EQ,         /* before the envelope, 0 */
  LE_IFX_AFL_KEY_MODE,       /* 0 low shelf, 1 bell, 2 high shelf, 3 low-pass,
                                4 band-pass, 5 high-pass; 5 */
  LE_IFX_AFL_KEY_FREQUENCY,  /* 30..15000 Hz, 200 */
  LE_IFX_AFL_KEY_Q,          /* 0.1..12, 0.707 */
  LE_IFX_AFL_KEY_GAIN,       /* -15..15 dB, 0 */
  LE_IFX_AFL_KEY_MONO,       /* 1 */
  LE_IFX_AFL_KEY_LISTEN,     /* 0 */
  LE_IFX_AFL_OUTPUT,         /* 0..1, 1 */
  LE_IFX_AFL_SOFT_CLIP,      /* 0 */
  LE_IFX_AFL_DRY_WET,        /* 0..1, 1 */
  LE_IFX_AFL_PARAMS
} le_ifx_auto_filter_param;

/* LE_INST_FX_OLD_AUTO_FILTER's parameters: each one's range, then its default. */
typedef enum le_ifx_old_auto_filter_param {
  LE_IFX_OAF_ON = 0,
  LE_IFX_OAF_TYPE,         /* 0 low-pass, 1 high-pass, 2 band-pass, 3 notch, 4
                              morph; 0 */
  LE_IFX_OAF_CIRCUIT,      /* of types 0 and 1: 0 clean, 1 OSR, 2 MS2, 3 SMP, 4
                              PRD; 0 */
  LE_IFX_OAF_OSR_CIRCUIT,  /* of the others, 0 */
  LE_IFX_OAF_STEEP,        /* 24 dB an octave, not 12; 1 */
  LE_IFX_OAF_CUTOFF,       /* a note, 20..135, 127 */
  LE_IFX_OAF_LIMIT,        /* the highest note it moves to, 127..135, 135 */
  LE_IFX_OAF_RESONANCE,    /* 0..1.25, 0 */
  LE_IFX_OAF_MORPH,        /* 0..1, 0 */
  LE_IFX_OAF_DRIVE,        /* 0..24 dB, 0 */
  LE_IFX_OAF_ENV_AMOUNT,   /* -127..127 semitones, 0 */
  LE_IFX_OAF_ATTACK,       /* 0.1..30 ms, 6 */
  LE_IFX_OAF_RELEASE,      /* 0.1..400 ms, 200 */
  LE_IFX_OAF_LFO_AMOUNT,   /* 0..30 semitones, 0 */
  LE_IFX_OAF_LFO_WAVE,     /* 0..6: sine, square, triangle, saw up, saw down,
                              random, random together; 0 */
  LE_IFX_OAF_LFO_RATE,     /* 0.01..10 Hz, 0.11 */
  LE_IFX_OAF_LFO_SYNC,     /* 0 */
  LE_IFX_OAF_LFO_BEATS,    /* 0..21, from 1/64 to 8 bars; 4 */
  LE_IFX_OAF_LFO_SPIN_ON,  /* 0 */
  LE_IFX_OAF_LFO_SPIN,     /* 0..0.5, 0 */
  LE_IFX_OAF_LFO_PHASE,    /* the right ahead, 0..360 degrees, 180 */
  LE_IFX_OAF_LFO_OFFSET,   /* while synced, 0..360 degrees, 0 */
  LE_IFX_OAF_LFO_ON,       /* 1 */
  LE_IFX_OAF_LFO_QUANTIZE, /* moves in steps, 0 */
  LE_IFX_OAF_LFO_GRID,     /* 0..9, from 1/32 to a bar; 2 */
  LE_IFX_OAF_PARAMS
} le_ifx_old_auto_filter_param;

/* One band of LE_INST_FX_MULTIBAND: each one's range, then its default. */
typedef enum le_ifx_multiband_band_param {
  LE_IFX_MBD_BAND_GAIN = 0,    /* -24..24 dB after the dynamics, 0 */
  LE_IFX_MBD_BAND_INPUT,       /* -24..24 dB before them, 0 */
  LE_IFX_MBD_BAND_SOLO,        /* the bands without it are silent, 0 */
  LE_IFX_MBD_BAND_ACTIVE,      /* its gains and dynamics, 1 */
  LE_IFX_MBD_BAND_ABOVE,       /* -80..0 dB, -20 */
  LE_IFX_MBD_BAND_BELOW,       /* -80..0 dB, -60 */
  LE_IFX_MBD_BAND_ABOVE_RATIO, /* what the gain does as the level passes it: -1
                                  holds the level there; -1..1, 0 */
  LE_IFX_MBD_BAND_BELOW_RATIO, /* and as it falls below: 1 lifts the level to
                                  it; -3..1, 0 */
  LE_IFX_MBD_BAND_ATTACK,      /* 0.1..5000 ms; 50, 10 and 5 */
  LE_IFX_MBD_BAND_RELEASE,     /* 0.1..5000 ms; 300, 200 and 100 */
  LE_IFX_MBD_BAND_PARAMS
} le_ifx_multiband_band_param;

/* LE_INST_FX_MULTIBAND's parameters: each one's range, then its default. With
 * one band, or two, the middle band is what is left. */
typedef enum le_ifx_multiband_param {
  LE_IFX_MBD_ON = 0,
  LE_IFX_MBD_LOW_MID,   /* 30..3000 Hz, 120 */
  LE_IFX_MBD_MID_HIGH,  /* 300..15000 Hz, 2500 */
  LE_IFX_MBD_LOW_ON,    /* there is a low band, 1 */
  LE_IFX_MBD_HIGH_ON,   /* a high one, 1 */
  LE_IFX_MBD_SOFT_KNEE, /* 1 */
  LE_IFX_MBD_PEAK,      /* follows peaks, not the power; 0 */
  LE_IFX_MBD_OUTPUT,    /* -24..24 dB, 0 */
  LE_IFX_MBD_AMOUNT,    /* of every gain and ratio, 0..1, 1 */
  LE_IFX_MBD_TIME,      /* a factor on every time, 0.1..10, 1 */
  LE_IFX_MBD_BANDS,     /* the low band's first setting, and on from it */
  LE_IFX_MBD_PARAMS = LE_IFX_MBD_BANDS + 3 * LE_IFX_MBD_BAND_PARAMS
} le_ifx_multiband_param;

/* LE_INST_FX_GRAIN_DELAY's parameters: each one's range, then its default. */
typedef enum le_ifx_grain_delay_param {
  LE_IFX_GDL_ON = 0,
  LE_IFX_GDL_FREQUENCY,    /* grains a second on each half, 1..150, 60 */
  LE_IFX_GDL_SPRAY,        /* a random time more, up to 500 ms, 0 */
  LE_IFX_GDL_PITCH,        /* -36..12 semitones, 0 */
  LE_IFX_GDL_RANDOM_PITCH, /* 0..161.2 thousandths of the speed, 0 */
  LE_IFX_GDL_FEEDBACK,     /* 0..0.95, 0 */
  LE_IFX_GDL_DRY_WET,      /* 0..1, 1 */
  LE_IFX_GDL_SYNC,         /* 1 */
  LE_IFX_GDL_TIME,         /* while not synced, 1..128 ms, 40 */
  LE_IFX_GDL_BEATS,        /* 1, 2, 3, 4, 5, 6, 8 or 16 sixteenths, 0..7; 1 */
  LE_IFX_GDL_SWING,        /* of the synced time, -0.333..0.333, 0 */
  LE_IFX_GDL_PARAMS
} le_ifx_grain_delay_param;

/* LE_INST_FX_EROSION's parameters: each one's range, then its default. */
typedef enum le_ifx_erosion_param {
  LE_IFX_ERO_ON = 0,
  LE_IFX_ERO_MODE, /* 0 noise, 1 one for each side, 2 a sine; 1 */
  LE_IFX_ERO_FREQUENCY, /* 300..18000 Hz, 5450 */
  LE_IFX_ERO_AMOUNT, /* 0..200, 0 */
  LE_IFX_ERO_WIDTH, /* of the noise's band, 0.1..2.5 octaves, 0.3 */
  LE_IFX_ERO_PARAMS
} le_ifx_erosion_param;

/* LE_INST_FX_TUBE's parameters: each one's range, then its default. */
typedef enum le_ifx_tube_param {
  LE_IFX_TUB_ON = 0,
  LE_IFX_TUB_DRY_WET, /* 0..1, 1 */
  LE_IFX_TUB_DRIVE, /* -15..15 dB, 0 */
  LE_IFX_TUB_OUTPUT, /* -15..15 dB, 0 */
  LE_IFX_TUB_BIAS, /* 0..1, 0 */
  LE_IFX_TUB_ENVELOPE, /* how far the level moves the bias, -3..3, 0 */
  LE_IFX_TUB_ATTACK, /* 1..400 ms, 5 */
  LE_IFX_TUB_RELEASE, /* 1..1500 ms, 35 */
  LE_IFX_TUB_TONE, /* -1..1, 0 */
  LE_IFX_TUB_TYPE, /* three shapes, 0..2; 0 */
  LE_IFX_TUB_OVERSAMPLE, /* four times, 0 */
  LE_IFX_TUB_PARAMS
} le_ifx_tube_param;

/* LE_INST_FX_VINYL's parameters: each one's range, then its default. */
typedef enum le_ifx_vinyl_param {
  LE_IFX_VNL_ON = 0,
  LE_IFX_VNL_PINCH_ON, /* 1 */
  LE_IFX_VNL_PINCH_FREQUENCY, /* 50..18000 Hz, 7500 */
  LE_IFX_VNL_PINCH_WIDTH, /* 0.1..3, 3 */
  LE_IFX_VNL_PINCH, /* 0..1, 0 */
  LE_IFX_VNL_HARD, /* the pinch squared, not rectified; 0 */
  LE_IFX_VNL_MONO, /* the pinch on the middle, not the sides; 0 */
  LE_IFX_VNL_TRACE_ON, /* 1 */
  LE_IFX_VNL_TRACE_FREQUENCY, /* 50..18000 Hz, 684 */
  LE_IFX_VNL_TRACE_WIDTH, /* 0.1..3, 0.32 */
  LE_IFX_VNL_TRACE, /* 0..1, 0 */
  LE_IFX_VNL_DRIVE, /* of both, 0..1, 1 */
  LE_IFX_VNL_DENSITY, /* 0..50, 10 */
  LE_IFX_VNL_CRACKLE, /* 0..1, 0 */
  LE_IFX_VNL_PARAMS
} le_ifx_vinyl_param;

/* LE_INST_FX_GATE's parameters: each one's range, then its default. */
typedef enum le_ifx_gate_param {
  LE_IFX_GAT_ON = 0,
  LE_IFX_GAT_THRESHOLD, /* an amplitude, 0..1.995, 0.251 */
  LE_IFX_GAT_RETURN, /* dB under it at which it closes, 0..24, 3 */
  LE_IFX_GAT_ATTACK, /* 0.02..150 ms, 3.5 */
  LE_IFX_GAT_HOLD, /* 1..1500 ms, 10 */
  LE_IFX_GAT_RELEASE, /* 0.1..3000 ms, 15 */
  LE_IFX_GAT_FLOOR, /* while closed, -75..0 dB, -40; -75 is silence */
  LE_IFX_GAT_FLIP, /* turns the sound down while it is over; 0 */
  LE_IFX_GAT_LOOKAHEAD, /* 0, 1.5 or 10 ms, 0..2; 1 */
  LE_IFX_GAT_LISTEN, /* the detector's sound in its place, 0 */
  LE_IFX_GAT_EQ_ON, /* the detector hears through a filter, 0 */
  LE_IFX_GAT_EQ_MODE, /* low shelf, bell, high shelf, low, band or high-pass, 0..5; 5 */
  LE_IFX_GAT_EQ_FREQ, /* 30..15000 Hz, 80 */
  LE_IFX_GAT_EQ_Q, /* 0.1..12, 0.707 */
  LE_IFX_GAT_EQ_GAIN, /* -15..15 dB, 0 */
  LE_IFX_GAT_PARAMS
} le_ifx_gate_param;

/* LE_INST_FX_OLD_FLANGER's parameters: each one's range, then its default. */
typedef enum le_ifx_old_flanger_param {
  LE_IFX_OFL_ON = 0,
  LE_IFX_OFL_TIME, /* 0.1..7 ms, 2.5 */
  LE_IFX_OFL_FEEDBACK, /* 0..0.99, 0.9 */
  LE_IFX_OFL_POSITIVE, /* the feedback, 1 */
  LE_IFX_OFL_DRY_WET, /* 0..1, 1 */
  LE_IFX_OFL_HIGH_PASS, /* 20..5000 Hz, 100 */
  LE_IFX_OFL_HIGH_QUALITY, /* the delay is never under 8 frames, 0 */
  LE_IFX_OFL_ENV_AMOUNT, /* how far the level moves it, -1..1, 0 */
  LE_IFX_OFL_ATTACK, /* 0.1..30 ms, 6 */
  LE_IFX_OFL_RELEASE, /* 0.1..400 ms, 200 */
  LE_IFX_OFL_LFO_AMOUNT, /* 0..1, 1 */
  LE_IFX_OFL_LFO_WAVE, /* sine, square, triangle, saw up or down, random, sine, 0..6; 0 */
  LE_IFX_OFL_LFO_RATE, /* 0.01..90 Hz, 1 */
  LE_IFX_OFL_LFO_SYNC, /* at the tempo, 0 */
  LE_IFX_OFL_LFO_BEATS, /* a cycle, 1/64 to 8 bars, 0..21; 4 */
  LE_IFX_OFL_LFO_SPIN_ON, /* the right side at another rate, not another phase; 0 */
  LE_IFX_OFL_LFO_SPIN, /* how much faster, 0..0.5, 0 */
  LE_IFX_OFL_LFO_PHASE, /* of the right side, 0..360 degrees, 180 */
  LE_IFX_OFL_LFO_OFFSET, /* of a cycle at the tempo, 0..360 degrees, 0 */
  LE_IFX_OFL_LFO_ON, /* 1 */
  LE_IFX_OFL_LFO_WIDTH, /* of the random wave, 0..1, 0.5 */
  LE_IFX_OFL_PARAMS
} le_ifx_old_flanger_param;

/* LE_INST_FX_OLD_PHASER's parameters: each one's range, then its default. */
typedef enum le_ifx_old_phaser_param {
  LE_IFX_OPH_ON = 0,
  LE_IFX_OPH_POLES, /* 1..8, 4 */
  LE_IFX_OPH_SPACE, /* all-passes of two poles, not one; 1 */
  LE_IFX_OPH_FREQUENCY, /* 70..18500 Hz, 1000 */
  LE_IFX_OPH_COLOR, /* 0..1, 0.5 */
  LE_IFX_OPH_FEEDBACK, /* 0..0.99, 0 */
  LE_IFX_OPH_DRY_WET, /* 0..1, 1 */
  LE_IFX_OPH_ENV_AMOUNT, /* how far the level moves it, -1..1, 0 */
  LE_IFX_OPH_ATTACK, /* 0.1..30 ms, 6 */
  LE_IFX_OPH_RELEASE, /* 0.1..400 ms, 200 */
  LE_IFX_OPH_LFO_AMOUNT, /* 0..1, 0 */
  LE_IFX_OPH_LFO_WAVE, /* sine, square, triangle, saw up or down, random, sine, 0..6; 0 */
  LE_IFX_OPH_LFO_RATE, /* 0.01..90 Hz, 1 */
  LE_IFX_OPH_LFO_SYNC, /* at the tempo, 0 */
  LE_IFX_OPH_LFO_BEATS, /* a cycle, 1/64 to 8 bars, 0..21; 4 */
  LE_IFX_OPH_LFO_SPIN_ON, /* the right side at another rate, not another phase; 0 */
  LE_IFX_OPH_LFO_SPIN, /* how much faster, 0..0.5, 0 */
  LE_IFX_OPH_LFO_PHASE, /* of the right side, 0..360 degrees, 180 */
  LE_IFX_OPH_LFO_OFFSET, /* of a cycle at the tempo, 0..360 degrees, 0 */
  LE_IFX_OPH_LFO_ON, /* 1 */
  LE_IFX_OPH_LFO_WIDTH, /* of the random wave, 0..1, 0.5 */
  LE_IFX_OPH_PARAMS
} le_ifx_old_phaser_param;

/* LE_INST_FX_OLD_REDUX's parameters: each one's range, then its default. */
typedef enum le_ifx_old_redux_param {
  LE_IFX_ORX_ON = 0,
  LE_IFX_ORX_BITS_ON, /* 0 */
  LE_IFX_ORX_BITS, /* 1..16, 16 */
  LE_IFX_ORX_HARD_ON, /* holds whole frames, 1 */
  LE_IFX_ORX_HARD, /* frames, 1..200, 1 */
  LE_IFX_ORX_SOFT, /* frames and parts of one, 1..20, 1 */
  LE_IFX_ORX_PARAMS
} le_ifx_old_redux_param;

/* LE_INST_FX_FILTER_DELAY's parameters: each one's range, then its default. */
typedef enum le_ifx_filter_delay_param {
  LE_IFX_FDL_ON = 0,
  LE_IFX_FDL_IN_1, /* the tap hears its side */
  LE_IFX_FDL_FILTER_1, /* 1 */
  LE_IFX_FDL_FREQUENCY_1, /* 50..18000 Hz */
  LE_IFX_FDL_WIDTH_1, /* 0.5..9 octaves, 4 */
  LE_IFX_FDL_SYNC_1, /* at the tempo, 1 */
  LE_IFX_FDL_BEATS_1, /* 1 to 6, 8 or 16 sixteenths, 0..7 */
  LE_IFX_FDL_SWING_1, /* a part of that time, -0.333..0.333, 0 */
  LE_IFX_FDL_TIME_1, /* 1..999 ms, 10 */
  LE_IFX_FDL_FEEDBACK_1, /* 0..1 */
  LE_IFX_FDL_PAN_1, /* -1..1 */
  LE_IFX_FDL_VOLUME_1, /* an amplitude, 0..1.995, 1.585 */
  LE_IFX_FDL_IN_2, /* as the first, of both sides */
  LE_IFX_FDL_FILTER_2, /* 1 */
  LE_IFX_FDL_FREQUENCY_2, /* 50..18000 Hz */
  LE_IFX_FDL_WIDTH_2, /* 0.5..9 octaves, 4 */
  LE_IFX_FDL_SYNC_2, /* at the tempo, 1 */
  LE_IFX_FDL_BEATS_2, /* 1 to 6, 8 or 16 sixteenths, 0..7 */
  LE_IFX_FDL_SWING_2, /* a part of that time, -0.333..0.333, 0 */
  LE_IFX_FDL_TIME_2, /* 1..999 ms, 10 */
  LE_IFX_FDL_FEEDBACK_2, /* 0..1 */
  LE_IFX_FDL_PAN_2, /* -1..1 */
  LE_IFX_FDL_VOLUME_2, /* an amplitude, 0..1.995, 1.585 */
  LE_IFX_FDL_IN_3, /* and of the right */
  LE_IFX_FDL_FILTER_3, /* 1 */
  LE_IFX_FDL_FREQUENCY_3, /* 50..18000 Hz */
  LE_IFX_FDL_WIDTH_3, /* 0.5..9 octaves, 4 */
  LE_IFX_FDL_SYNC_3, /* at the tempo, 1 */
  LE_IFX_FDL_BEATS_3, /* 1 to 6, 8 or 16 sixteenths, 0..7 */
  LE_IFX_FDL_SWING_3, /* a part of that time, -0.333..0.333, 0 */
  LE_IFX_FDL_TIME_3, /* 1..999 ms, 10 */
  LE_IFX_FDL_FEEDBACK_3, /* 0..1 */
  LE_IFX_FDL_PAN_3, /* -1..1 */
  LE_IFX_FDL_VOLUME_3, /* an amplitude, 0..1.995, 1.585 */
  LE_IFX_FDL_DRY, /* an amplitude, 0..1.995, 1.585 */
  LE_IFX_FDL_MODE, /* how a new time is reached: a tape, a fade or a jump, 0..2; 1 */
  LE_IFX_FDL_PARAMS
} le_ifx_filter_delay_param;

/* LE_INST_FX_ROAR's parameters: each one's range, then its default. */
typedef enum le_ifx_roar_param {
  LE_IFX_ROA_ON = 0,
  LE_IFX_ROA_INPUT, /* a gain, 0.06..15.8, 1 */
  LE_IFX_ROA_TONE, /* less below and more above, -1..1, 0 */
  LE_IFX_ROA_TONE_HZ, /* 80..2000 Hz, 180 */
  LE_IFX_ROA_COLOR, /* the tone is undone after the stages, 0 */
  LE_IFX_ROA_ROUTING, /* single, serial, parallel, multi band, mid side, feedback, 0..5; 3 */
  LE_IFX_ROA_BLEND, /* of the first two stages, 0..1, 0.5 */
  LE_IFX_ROA_LOW_HZ, /* 20..5000 Hz, 200 */
  LE_IFX_ROA_HIGH_HZ, /* 200..18000 Hz, 2000 */
  LE_IFX_ROA_ON_1, /* a stage that is off is silent, 1 */
  LE_IFX_ROA_SHAPER_ON_1, /* 1 */
  LE_IFX_ROA_SHAPER_1, /* the curve, 0..11, 0 */
  LE_IFX_ROA_AMOUNT_1, /* 0..1, 0 */
  LE_IFX_ROA_BIAS_1, /* -1..1, 0 */
  LE_IFX_ROA_TRIM_1, /* a gain, 0.06..15.8, 1 */
  LE_IFX_ROA_FILTER_ON_1, /* 1 */
  LE_IFX_ROA_FILTER_1, /* low, band and high pass, notch, peak, morph, comb, resampling, dispersion, 0..8; 0 */
  LE_IFX_ROA_FREQUENCY_1, /* 20..20000 Hz, 16000 */
  LE_IFX_ROA_RESONANCE_1, /* 0..1, 0.1 */
  LE_IFX_ROA_MORPH_1, /* 0..1, 0 */
  LE_IFX_ROA_PEAK_1, /* a gain, 0.25..4, 1 */
  LE_IFX_ROA_FILTER_FIRST_1, /* before the curve, 0 */
  LE_IFX_ROA_ON_2, /* as of the first */
  LE_IFX_ROA_SHAPER_ON_2, /* as of the first */
  LE_IFX_ROA_SHAPER_2, /* as of the first */
  LE_IFX_ROA_AMOUNT_2, /* as of the first */
  LE_IFX_ROA_BIAS_2, /* as of the first */
  LE_IFX_ROA_TRIM_2, /* as of the first */
  LE_IFX_ROA_FILTER_ON_2, /* as of the first */
  LE_IFX_ROA_FILTER_2, /* as of the first */
  LE_IFX_ROA_FREQUENCY_2, /* as of the first */
  LE_IFX_ROA_RESONANCE_2, /* as of the first */
  LE_IFX_ROA_MORPH_2, /* as of the first */
  LE_IFX_ROA_PEAK_2, /* as of the first */
  LE_IFX_ROA_FILTER_FIRST_2, /* as of the first */
  LE_IFX_ROA_ON_3, /* as of the first */
  LE_IFX_ROA_SHAPER_ON_3, /* as of the first */
  LE_IFX_ROA_SHAPER_3, /* as of the first */
  LE_IFX_ROA_AMOUNT_3, /* as of the first */
  LE_IFX_ROA_BIAS_3, /* as of the first */
  LE_IFX_ROA_TRIM_3, /* as of the first */
  LE_IFX_ROA_FILTER_ON_3, /* as of the first */
  LE_IFX_ROA_FILTER_3, /* as of the first */
  LE_IFX_ROA_FREQUENCY_3, /* as of the first */
  LE_IFX_ROA_RESONANCE_3, /* as of the first */
  LE_IFX_ROA_MORPH_3, /* as of the first */
  LE_IFX_ROA_PEAK_3, /* as of the first */
  LE_IFX_ROA_FILTER_FIRST_3, /* as of the first */
  LE_IFX_ROA_FEEDBACK, /* 0..1, 0 */
  LE_IFX_ROA_FEEDBACK_MODE, /* a time, a note value, a triplet, a dotted one, a pitch, 0..4; 0 */
  LE_IFX_ROA_FEEDBACK_TIME, /* 0.001..0.5 s, 0.018 */
  LE_IFX_ROA_FEEDBACK_SYNC, /* 1/128 to a whole note, -7..0, -4 */
  LE_IFX_ROA_FEEDBACK_NOTE, /* a key, 12..84, 33 */
  LE_IFX_ROA_FEEDBACK_HZ, /* 50..18000 Hz, 1000 */
  LE_IFX_ROA_FEEDBACK_WIDTH, /* 0.5..9 octaves, 8 */
  LE_IFX_ROA_FEEDBACK_INVERT, /* 0 */
  LE_IFX_ROA_FEEDBACK_GATE, /* it dies once the sound has stopped, 1 */
  LE_IFX_ROA_LFO1_TIME, /* Hz, a note value, a triplet, a dotted one, sixteenths, 0..4; 1 */
  LE_IFX_ROA_LFO1_HZ, /* 0.01..10, 1 */
  LE_IFX_ROA_LFO1_SYNC, /* 1/64 to 8 bars, -6..3, 0 */
  LE_IFX_ROA_LFO1_SIXTEENTHS, /* 1..64, 8 */
  LE_IFX_ROA_LFO1_WAVE, /* sine, triangle, square, ramp up or down, 0..4; 1 */
  LE_IFX_ROA_LFO1_MORPH, /* -1..1, 0 */
  LE_IFX_ROA_LFO1_SMOOTH, /* 0..1, 0.05 */
  LE_IFX_ROA_LFO2_TIME, /* Hz, a note value, a triplet, a dotted one, sixteenths, 0..4; 1 */
  LE_IFX_ROA_LFO2_HZ, /* 0.01..10, 1 */
  LE_IFX_ROA_LFO2_SYNC, /* 1/64 to 8 bars, -6..3, 0 */
  LE_IFX_ROA_LFO2_SIXTEENTHS, /* 1..64, 8 */
  LE_IFX_ROA_LFO2_WAVE, /* sine, triangle, square, ramp up or down, 0..4; 1 */
  LE_IFX_ROA_LFO2_MORPH, /* -1..1, 0 */
  LE_IFX_ROA_LFO2_SMOOTH, /* 0..1, 0.05 */
  LE_IFX_ROA_NOISE_TIME, /* Hz, a note value, a triplet, a dotted one, sixteenths, 0..4; 1 */
  LE_IFX_ROA_NOISE_HZ, /* 0.01..10, 1 */
  LE_IFX_ROA_NOISE_SYNC, /* 1/64 to 8 bars, -6..3, -2 */
  LE_IFX_ROA_NOISE_SIXTEENTHS, /* 1..64, 4 */
  LE_IFX_ROA_NOISE_TYPE, /* smooth, wandering, held, brown, 0..3; 0 */
  LE_IFX_ROA_NOISE_SMOOTH, /* 0..1, 0.05 */
  LE_IFX_ROA_ENV_AMOUNT, /* a gain, 1..63, 1 */
  LE_IFX_ROA_ENV_ATTACK, /* 0..0.1 s, 0.001 */
  LE_IFX_ROA_ENV_HOLD, /* 1 */
  LE_IFX_ROA_ENV_RELEASE, /* 0.01..3 s, 0.1 */
  LE_IFX_ROA_ENV_THRESHOLD, /* 0..1, 0 */
  LE_IFX_ROA_ENV_HZ, /* 50..18000 Hz, 1000 */
  LE_IFX_ROA_ENV_WIDTH, /* 0.5..9 octaves, 8 */
  LE_IFX_ROA_MODULATION, /* of all four, 0..2, 1 */
  LE_IFX_ROA_STEPPED, /* note values and pitches move in whole steps, 1 */
  LE_IFX_ROA_COMPRESSION, /* 0..1, 0.25 */
  LE_IFX_ROA_COMPRESSOR_PASS, /* it does not hear the bass, 1 */
  LE_IFX_ROA_OUTPUT, /* a gain, 0.004..4, 1 */
  LE_IFX_ROA_DRY_WET, /* 0..1, 1 */
  LE_IFX_ROA_HIGH_QUALITY, /* the curves run at a higher rate, 0 */
  /* from here on how much LFO 1, LFO 2, the envelope and the noise each move
   * INPUT, TONE, TONE_HZ and BLEND, AMOUNT, BIAS, TRIM, FREQUENCY, RESONANCE,
   * MORPH and PEAK of each stage, FEEDBACK, its time, HZ and WIDTH, OUTPUT,
   * DRY_WET, the rate and MORPH of each LFO, and the noise's rate: -1..1, 0 */
  LE_IFX_ROA_MATRIX,
  LE_IFX_ROA_MATRIX_LAST = LE_IFX_ROA_MATRIX + 36 * 4 - 1,
  LE_IFX_ROA_PARAMS
} le_ifx_roar_param;

/* LE_INST_FX_SPECTRAL_TIME's parameters: each one's range, then its
 * default. */
typedef enum le_ifx_spectral_time_param {
  LE_IFX_SPT_ON = 0,
  LE_IFX_SPT_FREEZER, /* it can freeze the sound, 0 */
  LE_IFX_SPT_FREEZE, /* it is frozen, 0 */
  LE_IFX_SPT_AVOID_ONSETS, /* it waits for a strike to be over, 0 */
  LE_IFX_SPT_RETRIGGER, /* frozen anew again and again, 0 */
  LE_IFX_SPT_RETRIGGER_SYNC, /* at each strike or at intervals, 0, 1; 0 */
  LE_IFX_SPT_INTERVAL_SYNC, /* seconds or a note value, 0, 1; 0 */
  LE_IFX_SPT_INTERVAL, /* 0.02..10 s, 0.5 */
  LE_IFX_SPT_INTERVAL_NOTE, /* 1/64 to 8 bars, 0..21, 6 */
  LE_IFX_SPT_FADE, /* into the next, or in and out, 0, 1; 0 */
  LE_IFX_SPT_FADE_IN, /* 0.002..10 s, 0.002 */
  LE_IFX_SPT_CROSSFADE, /* of the interval, 0..1, 0 */
  LE_IFX_SPT_FADE_OUT, /* 0.02..10 s, 0.04 */
  LE_IFX_SPT_SENSITIVITY, /* to strikes, 0..1, 0.5 */
  LE_IFX_SPT_DELAY, /* 1 */
  LE_IFX_SPT_TIME_UNIT, /* seconds, a note value, sixteenths, triplet or dotted ones, 0..4; 0 */
  LE_IFX_SPT_TIME, /* 0.01..3 s, 0.25 */
  LE_IFX_SPT_TIME_NOTE, /* 1/64 to 8 bars, 0..21, 15 */
  LE_IFX_SPT_SIXTEENTHS, /* 1..16, 3 */
  LE_IFX_SPT_FEEDBACK, /* 0..1, 0 */
  LE_IFX_SPT_TILT, /* high or low sound comes later, -2..2 s, 0 */
  LE_IFX_SPT_SPRAY, /* 0..0.4 s, 0 */
  LE_IFX_SPT_MASK, /* keeps both from low or high sound, -1..1, 0 */
  LE_IFX_SPT_SPREAD, /* 0..1, 0 */
  LE_IFX_SPT_SHIFT, /* -400..400 Hz, 0 */
  LE_IFX_SPT_DELAY_DRY_WET, /* 0..1, 0.5 */
  LE_IFX_SPT_INPUT, /* what goes in, 0..1, 1 */
  LE_IFX_SPT_RESOLUTION, /* 0..3, 1 */
  LE_IFX_SPT_DRY_WET, /* 0..1, 0.5 */
  LE_IFX_SPT_DRY_AT_ONCE, /* the dry sound does not wait for the other, 0 */
  LE_IFX_SPT_DELAY_FIRST, /* 0 */
  LE_IFX_SPT_PARAMS
} le_ifx_spectral_time_param;

/* LE_INST_FX_VOCODER's parameters: each one's range, then its default. */
typedef enum le_ifx_vocoder_param {
  LE_IFX_VOC_ON = 0,
  LE_IFX_VOC_BANDS, /* 4 to 40 in fours, 0..9, 4 */
  LE_IFX_VOC_LOW, /* of the lowest band, 20..2000 Hz, 80 */
  LE_IFX_VOC_HIGH, /* of the highest, 200..18000 Hz, 12000 */
  LE_IFX_VOC_FORMANT, /* moves the carrier's bands, -36..36 semitones, 0 */
  LE_IFX_VOC_WIDTH, /* of each band, 0.1..2, 1 */
  LE_IFX_VOC_RETRO, /* the lower a band the wider, 0 */
  LE_IFX_VOC_GATE, /* a band below it is silent, -60..12 dB, -60 */
  LE_IFX_VOC_OUTPUT, /* -24..24 dB, 0 */
  LE_IFX_VOC_ATTACK, /* 1..1000 ms, 1 */
  LE_IFX_VOC_RELEASE, /* 10..30000 ms, 150 */
  LE_IFX_VOC_UNVOICED_SENSITIVITY, /* 0..1, 0.5 */
  LE_IFX_VOC_UNVOICED_SLOW, /* 0 */
  LE_IFX_VOC_UNVOICED, /* noise for hisses, 0.000316..1; the least is none, which is the default */
  LE_IFX_VOC_CARRIER, /* 0 noise, 2 the sound itself; 0 */
  LE_IFX_VOC_NOISE_RATE, /* 100..20000 Hz, 20000 */
  LE_IFX_VOC_NOISE_DENSITY, /* 0..1, 1 */
  LE_IFX_VOC_ENHANCE, /* every band of the carrier as loud, 0 */
  LE_IFX_VOC_DEPTH, /* of the envelopes, 0..2, 1 */
  LE_IFX_VOC_STEREO, /* mono, a stereo carrier, or each side by itself, 0..2; 1 */
  LE_IFX_VOC_DRY_WET, /* 0..1, 1 */
  LE_IFX_VOC_LEVEL, /* of each of the 40 bands, 0..1, 1 */
  LE_IFX_VOC_LEVEL_LAST = LE_IFX_VOC_LEVEL + 39,
  LE_IFX_VOC_PARAMS
} le_ifx_vocoder_param;

/* LE_INST_FX_RESONATORS's parameters: each one's range, then its default. */
typedef enum le_ifx_resonators_param {
  LE_IFX_RSN_ON = 0,
  LE_IFX_RSN_FILTER_ON, /* 1 */
  LE_IFX_RSN_FILTER_FREQUENCY, /* 50..8000 Hz, 500 */
  LE_IFX_RSN_FILTER_MODE, /* low, high or band-pass, or a notch, 0..3; 2 */
  LE_IFX_RSN_POSITIVE, /* all harmonics, or an octave lower and only the odd ones; 1 */
  LE_IFX_RSN_DECAY, /* 0..100, 50 */
  LE_IFX_RSN_EVEN, /* high notes ring as long as low ones, 1 */
  LE_IFX_RSN_COLOR, /* 0..100, 90 */
  LE_IFX_RSN_WIDTH, /* of the second to the fifth, 0..1, 1 */
  LE_IFX_RSN_DRY_WET, /* 0..1, 0.5 */
  LE_IFX_RSN_GAIN, /* of the wet sound, -15..15 dB, 0 */
  LE_IFX_RSN_ON_1, /* the first resonator, 1 */
  LE_IFX_RSN_NOTE, /* its MIDI note, 12..84, 48 */
  LE_IFX_RSN_TUNE_1, /* of all of them, -50..50 cents, 0 */
  LE_IFX_RSN_GAIN_1, /* a gain, 0.0003..2, 1 */
  LE_IFX_RSN_ON_2, /* the next four, 0 */
  LE_IFX_RSN_PITCH_2, /* from the first, -24..24 semitones, 0 */
  LE_IFX_RSN_TUNE_2,
  LE_IFX_RSN_GAIN_2,
  LE_IFX_RSN_GAIN_5 = LE_IFX_RSN_GAIN_2 + 12, /* the others in the same order */
  LE_IFX_RSN_PARAMS
} le_ifx_resonators_param;

/* LE_INST_FX_CORPUS's parameters: each one's range, then its default. */
typedef enum le_ifx_corpus_param {
  LE_IFX_CRP_ON = 0,
  LE_IFX_CRP_TYPE, /* beam, marimba, string, membrane, plate, pipe, tube, 0..6; 0 */
  LE_IFX_CRP_QUALITY, /* 4, 16, 30 or 70 modes, 0..3; 2 */
  LE_IFX_CRP_DECAY, /* 0..1, 0.5 */
  LE_IFX_CRP_OFF_DECAY, /* while GATE waits for a note, 0..1, 0 */
  LE_IFX_CRP_MATERIAL, /* -1..1, 0 */
  LE_IFX_CRP_BRIGHTNESS, /* -1..1, 0 */
  LE_IFX_CRP_INHARMONICS, /* -1..1, 0 */
  LE_IFX_CRP_RATIO, /* of a membrane's or plate's sides, 0..1, 0.5 */
  LE_IFX_CRP_RADIUS, /* a pipe's or tube's, 0..1, 0.5 */
  LE_IFX_CRP_OPENING, /* a pipe's, 0..1, 1 */
  LE_IFX_CRP_TUNE, /* 0..1, 0.5 */
  LE_IFX_CRP_NOTES, /* tuned by notes, of which none come: the lowest; 0 */
  LE_IFX_CRP_TRANSPOSE, /* with NOTES, -48..48, 0 */
  LE_IFX_CRP_FINE, /* with NOTES, -50..50 cents, 0 */
  LE_IFX_CRP_SPREAD, /* one side up and the other down, -1..1, 0 */
  LE_IFX_CRP_GATE, /* rings only while a note is held, 0 */
  LE_IFX_CRP_HIT, /* -1..1, 0.5 */
  LE_IFX_CRP_LISTEN_L, /* -1..1, 0.1 */
  LE_IFX_CRP_LISTEN_R, /* -1..1, 0.9 */
  LE_IFX_CRP_BLEED, /* of the sound itself, 0..1, 0 */
  LE_IFX_CRP_LFO_ON, /* it moves the pitch, 0 */
  LE_IFX_CRP_LFO_WAVE, /* sine, square, triangle, saw up or down, random held or gliding, 0..6; 0 */
  LE_IFX_CRP_LFO_SYNC, /* 0 */
  LE_IFX_CRP_LFO_RATE, /* 0..1, 0.5 */
  LE_IFX_CRP_LFO_NOTE, /* 8 bars to 1/64, 0..21, 4 */
  LE_IFX_CRP_LFO_SPIN_ON, /* the sides at two rates, 0 */
  LE_IFX_CRP_LFO_PHASE, /* between the sides, 0..360, 180 */
  LE_IFX_CRP_LFO_SPIN, /* 0..0.5, 0 */
  LE_IFX_CRP_LFO_OFFSET, /* 0..360, 0 */
  LE_IFX_CRP_LFO_AMOUNT, /* 0..1, 0 */
  LE_IFX_CRP_FILTER_ON, /* what it hears, 0 */
  LE_IFX_CRP_FILTER_FREQUENCY, /* 50..18000 Hz, 1000 */
  LE_IFX_CRP_FILTER_WIDTH, /* 0.5..9 octaves, 4 */
  LE_IFX_CRP_DRIVE, /* 0..1, 0.5 */
  LE_IFX_CRP_WIDTH, /* 0..1, 1 */
  LE_IFX_CRP_DRY_WET, /* 0..1, 0.5 */
  LE_IFX_CRP_PARAMS
} le_ifx_corpus_param;

/* LE_INST_FX_BEAT_REPEAT's parameters: each one's range, then its default. */
typedef enum le_ifx_beat_repeat_param {
  LE_IFX_BRP_ON = 0,
  LE_IFX_BRP_CHANCE, /* that it repeats, 0..1, 1 */
  LE_IFX_BRP_INTERVAL, /* how often it may: 1/32 to 4 bars, doubling, 0..7; 5 */
  LE_IFX_BRP_OFFSET, /* and how much later, in sixteenths, 0..15; 0 */
  LE_IFX_BRP_GATE, /* for how long: 1 to 16 sixteenths, then 2, 3 or 4 bars, 0..18; 6 */
  LE_IFX_BRP_GRID, /* of each repeat: 1/256 to a bar, 0..15; 7 */
  LE_IFX_BRP_NO_TRIPLETS, /* 0 */
  LE_IFX_BRP_VARIATION, /* how far the grid strays, 0..10; 0 */
  LE_IFX_BRP_VARIES, /* each time it starts, every 1/4, 1/8 or 1/16, or with each repeat, 0..4; 0 */
  LE_IFX_BRP_DECAY, /* 0..1, 0 */
  LE_IFX_BRP_PITCH_DECAY, /* 0..1, 0 */
  LE_IFX_BRP_PITCH, /* semitones down, 0..12, 0 */
  LE_IFX_BRP_MIX, /* with the sound itself, in its place, or alone, 0..2; 0 */
  LE_IFX_BRP_VOLUME, /* of the repeats, a gain, 0.0003..2, 1 */
  LE_IFX_BRP_FILTER_ON, /* of the repeats, 0 */
  LE_IFX_BRP_FILTER_FREQUENCY, /* 50..18000 Hz, 1000 */
  LE_IFX_BRP_FILTER_WIDTH, /* 0.5..9 octaves, 4 */
  LE_IFX_BRP_REPEAT, /* at once, and until it is off again, 0 */
  LE_IFX_BRP_PARAMS
} le_ifx_beat_repeat_param;

/* LE_INST_FX_SPECTRAL_RESONATOR's parameters: each one's range, then its
 * default. */
typedef enum le_ifx_spectral_resonator_param {
  LE_IFX_SRS_ON = 0,
  LE_IFX_SRS_NOTES, /* tuned by notes, of which none come, 0 */
  LE_IFX_SRS_POLY, /* with NOTES, heard only while one is held, 0 */
  LE_IFX_SRS_GATE, /* the same without POLY, 0 */
  LE_IFX_SRS_VOICES, /* 2, 4, 8 or 16, 1..4; 3 */
  LE_IFX_SRS_BY_NOTE, /* tuned by NOTE, 0 */
  LE_IFX_SRS_FREQUENCY, /* 8.2..2000 Hz, 110 */
  LE_IFX_SRS_NOTE, /* 0..96, 45 */
  LE_IFX_SRS_SHIFT, /* of the sound against the sines, -48..48 semitones, 0 */
  LE_IFX_SRS_STRETCH, /* between the harmonics, -1..1, 0 */
  LE_IFX_SRS_DECAY, /* 0.001..20 s, 0.222 */
  LE_IFX_SRS_HIGH_DAMP, /* 0..1, 0 */
  LE_IFX_SRS_LOW_DAMP, /* 0..1, 0 */
  LE_IFX_SRS_MODE, /* none, chorus, wander or granular, 0..3; 0 */
  LE_IFX_SRS_RATE, /* 0..1, 0.1 */
  LE_IFX_SRS_PITCH, /* how far MODE moves it, 0..4 semitones, 0 */
  LE_IFX_SRS_HARMONICS, /* 1..256, 256 */
  LE_IFX_SRS_UNISON, /* 1, 2, 4 or 8 sines a harmonic, 0..3; 0 */
  LE_IFX_SRS_UNISON_AMOUNT, /* between them, 0..1 semitones, 0.1 */
  LE_IFX_SRS_INPUT, /* -24..24 dB, 0 */
  LE_IFX_SRS_DRY_WET, /* 0..1, 1 */
  LE_IFX_SRS_PARAMS
} le_ifx_spectral_resonator_param;

/* The most parameters any effect takes. */
#define LE_INST_FX_MAX_PARAMS 240

/* Reads the value each parameter of effect `effect` (LE_INST_FX_*) starts at
 * into `out`: `count` floats, exactly the effect's parameter count. A pure
 * read, from any thread. Returns LE_OK or LE_ERR_INVALID. */
LE_EXPORT int32_t le_inst_fx_defaults(int32_t effect, float* out, int32_t count);

/* A sound an effect plays, an impulse response: `frames` frames of each of
 * `channels` (1, 2, or 4: what the left gives the left and the right, then
 * what the right gives them), one channel after another. 0 frames: none. */
typedef struct le_inst_fx_sound {
  const float* samples;
  int32_t frames;
  int32_t channels;
  int32_t sample_rate;
} le_inst_fx_sound;

/* Gives `slot` the `count` effects of `effects` (LE_INST_FX_*, in the order
 * the sound passes them; 0: none), from the next block. `values` holds every
 * effect's parameters one after another, each clamped to its range (NULL:
 * the defaults). `sounds` holds one for each effect, copied, or is NULL when
 * none has one; only LE_INST_FX_HYBRID takes one. They fade in over 5 ms from
 * the effects before. Reset by configure, as the slot's instrument is.
 * Allocates, so never from the audio thread; from one thread at a time.
 * Returns LE_OK, LE_ERR_INVALID (a bad slot, count, effect, sound or NaN
 * value: nothing changed), LE_ERR_CAPACITY (out of memory: the slot has none
 * then) or LE_ERR_NOT_RUNNING before configure. */
LE_EXPORT int32_t le_engine_set_instrument_effects(le_engine* engine, int32_t slot,
                                                   const int32_t* effects, int32_t count,
                                                   const float* values,
                                                   const le_inst_fx_sound* sounds);

/* Whether memory has room for `bytes` more of the instruments' sounds, with the
 * old Undo steps that a sound takes the place of. None goes for the question. 0 for no engine and before configure. */
LE_EXPORT int32_t le_engine_instrument_sound_fits(le_engine* engine, int64_t bytes);

/* The bytes that a slot playing these effects takes (the arguments of
 * le_engine_set_instrument_effects); 0 for none, and for arguments it refuses. */
LE_EXPORT int64_t le_engine_instrument_effects_bytes(le_engine* engine, const int32_t* effects,
                                                     int32_t count, const float* values,
                                                     const le_inst_fx_sound* sounds);

/* The bytes that one instance of `device` takes in a rack as it is handed over,
 * without its samples and effects; 0 for none and for a code that is no device.
 * Meld's Noise Loop buffers are not in it: they take memory on their first use. */
LE_EXPORT int64_t le_engine_instrument_device_bytes(int32_t device);

/* Sets every parameter of effect `index` of the slot's strip, which is an
 * `effect` (its parameter count of them), from the next block. Returns LE_OK,
 * LE_ERR_INVALID (a bad slot, another effect or none at `index`, NULL or a NaN
 * value) or
 * LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_set_instrument_effect_params(le_engine* engine, int32_t slot,
                                                         int32_t index, int32_t effect,
                                                         const float* values);

/* ---- Racks (SEG-109) -------------------------------------------------------
 * LE_INST_DEVICE_RACK plays several instruments side by side: chains, each an
 * instrument with its own effects, that play the notes in their ranges; pads,
 * chains that answer one key; and returns, chains that play what the others
 * send them. A chain may hold a rack in place of an instrument.
 *
 * A rack is handed over whole, off the audio thread and from one thread at a
 * time: le_engine_begin_instrument_rack, then for each chain
 * le_engine_add_rack_chain and what it plays (its effects, its samples or
 * wavetables with the chain's number), then
 * le_engine_commit_instrument_rack. le_engine_set_instrument_device with
 * LE_INST_DEVICE_RACK (which takes no values) then has the slot play it. */

/* The most chains one rack holds, returns and nested chains included. */
#define LE_INST_CHAINS_MAX 128
/* The most returns one rack has. */
#define LE_INST_SENDS_MAX 6
#define LE_INST_CHOKE_GROUPS 16

/* The keys or velocities `lo`..`hi` (0..127) a chain plays: at their own
 * velocity from `fade_lo` to `fade_hi`, and softer towards the ends. */
typedef struct le_inst_range {
  int32_t lo, hi;
  int32_t fade_lo, fade_hi;
} le_inst_range;

typedef struct le_inst_chain {
  int32_t rack;      /* the chain that is the rack this is in, added before it,
                      * or -1 for the slot's own */
  int32_t device;    /* LE_INST_DEVICE_*, LE_INST_DEVICE_RACK for a rack of the
                      * chains that name it, LE_INST_DEVICE_NONE for a return */
  int32_t is_return; /* 0/1; a return is given no notes, only its rack, where
                      * it plays and what it sends */
  int32_t pad_note;  /* the only key a pad answers, 0..127; -1: no pad */
  int32_t play_note; /* the note a pad plays its instrument at */
  int32_t choke;     /* a pad silences the others of its group: 1..16, 0 none */
  int32_t out;       /* the return it plays into, 0 the first added; -1: the
                      * rack's sound */
  le_inst_range key; /* of a chain that is no pad, as `velocity` */
  le_inst_range velocity;
  float send[LE_INST_SENDS_MAX]; /* gains to its rack's returns, in the order
                                  * they are added: 0..4 */
  /* What its instrument's modulation wheel, pressure and slide rest at,
   * 0..1; below 0, as those of the rack it is in, which rest at 0. A wheel or
   * pressure above it takes its place. */
  float modulation, pressure, slide;
} le_inst_chain;

/* The note effects a chain plays its notes through (SEG-109). */
enum {
  LE_NOTE_FX_VELOCITY = 1, /* le_nfx_velocity_param */
  LE_NOTE_FX_CHORD = 2,    /* le_nfx_chord_param */
  LE_NOTE_FX_PITCH = 3,    /* le_nfx_pitch_param */
  LE_NOTE_FX_SCALE = 4,    /* le_nfx_scale_param */
  LE_NOTE_FX_RANDOM = 5,   /* le_nfx_random_param */
  LE_NOTE_FX_ARPEGGIATOR = 6, /* le_nfx_arp_param */
  LE_NOTE_FX_LENGTH = 7,      /* le_nfx_length_param */
};

/* The most note effects one chain has. */
#define LE_NOTE_FX_MAX 8
/* The most parameters any note effect takes. */
#define LE_NOTE_FX_MAX_PARAMS 19

/* Velocities from LOWEST to LOWEST + RANGE, curved, come out from MIN_OUT to
 * MAX_OUT. */
typedef enum le_nfx_velocity_param {
  LE_NFX_VEL_DRIVE = 0, /* -1..1: louder or softer throughout */
  LE_NFX_VEL_COMPAND,   /* -1..1: away from the middle, or towards it */
  LE_NFX_VEL_RANDOM,    /* 0..127: the most a velocity is off by */
  LE_NFX_VEL_MODE,      /* outside the range: 0 the nearest end, 1 no note; 2 every
                         * note at MAX_OUT */
  LE_NFX_VEL_MAX_OUT,   /* 0..127, as those below */
  LE_NFX_VEL_MIN_OUT,
  LE_NFX_VEL_RANGE,
  LE_NFX_VEL_LOWEST,
  LE_NFX_VEL_PARAMS
} le_nfx_velocity_param;

/* Up to six notes with each note. */
typedef enum le_nfx_chord_param {
  LE_NFX_CHORD_SHIFT_1 = 0,    /* semitones, -36..36; 0, or one before it: no note */
  LE_NFX_CHORD_VELOCITY_1 = 6, /* of the note's velocity, 0.01..2 */
  LE_NFX_CHORD_CHANCE_1 = 12,  /* 0..1 */
  LE_NFX_CHORD_PARAMS = 18
} le_nfx_chord_param;

/* Moves notes by PITCH. */
typedef enum le_nfx_pitch_param {
  LE_NFX_PITCH_PITCH = 0, /* semitones, -128..128 */
  LE_NFX_PITCH_LOWEST,    /* 0..127 */
  LE_NFX_PITCH_RANGE,     /* 0..127, from the lowest */
  LE_NFX_PITCH_MODE,      /* 0 plays the notes in the range only, 1 wraps what comes
                           * out into it, 2 holds it to its ends */
  LE_NFX_PITCH_PARAMS
} le_nfx_pitch_param;

/* Gives each of an octave's notes another. */
typedef enum le_nfx_scale_param {
  LE_NFX_SCALE_BASE = 0,  /* the key the octave starts at, 0..11 */
  LE_NFX_SCALE_TRANSPOSE, /* semitones, -36..36 */
  LE_NFX_SCALE_FOLD,      /* 0/1: none moves by more than 6 semitones */
  LE_NFX_SCALE_LOWEST,    /* 0..127: the notes from here on */
  LE_NFX_SCALE_RANGE,     /* 0..128: up to this many above are given another */
  LE_NFX_SCALE_NOTE_0,    /* and the notes, in semitones from the octave's start,
                           * 0..12; -1: none */
  LE_NFX_SCALE_PARAMS = LE_NFX_SCALE_NOTE_0 + 12
} le_nfx_scale_param;

/* Moves notes by chance: by SCALE semitones times 1 to CHOICES. */
typedef enum le_nfx_random_param {
  LE_NFX_RANDOM_CHANCE = 0, /* 0..1 */
  LE_NFX_RANDOM_CHOICES,    /* 1..24 */
  LE_NFX_RANDOM_SCALE,      /* 1..24 */
  LE_NFX_RANDOM_SIGN,       /* 0 up, 1 down, 2 both */
  LE_NFX_RANDOM_ALTERNATE,  /* 0/1: one after another, not by chance */
  LE_NFX_RANDOM_PARAMS
} le_nfx_random_param;

/* Plays the keys held one after another, in time with the song. */
typedef enum le_nfx_arp_param {
  LE_NFX_ARP_MODE = 0, /* the order: 0 up, 1 down, 2 up and down, 3 down and up, 4
                        * and 5 those with the ends twice, 6 converge, 7 diverge,
                        * 8 both, 9 the highest between, 10 and back, 11 the
                        * lowest between, 12 and back, 13 as struck, 14 all at
                        * once, 15 random, 16 every key once at random, 17 one
                        * random order */
  LE_NFX_ARP_OFFSET,   /* the step it starts at, -8..8 */
  LE_NFX_ARP_REPEATS,  /* how often it plays, 0..16; 0: on and on */
  LE_NFX_ARP_SYNC,     /* 0/1: RATE, not TIME, says how long a step is */
  LE_NFX_ARP_RATE,     /* 1/32 to 4 quarter notes, 0..13 */
  LE_NFX_ARP_TIME,     /* 10..1000 ms */
  LE_NFX_ARP_GATE,     /* how much of a step a key lasts, 1..200 % */
  LE_NFX_ARP_RESTART,  /* the pattern starts again: 0 never, 1 with each new key,
                        * 2 every RESTART_BEATS */
  LE_NFX_ARP_RESTART_BEATS, /* a quarter note to 4 bars, 0..14 */
  LE_NFX_ARP_HOLD,     /* 0/1: it goes on once the keys are let go */
  LE_NFX_ARP_SCALE,    /* DISTANCE is in 0 semitones, 1 steps of the major scale of
                        * KEY, 2 of the minor */
  LE_NFX_ARP_KEY,      /* 0..11 */
  LE_NFX_ARP_OCTAVES,  /* how often it moves by DISTANCE, 0..8 */
  LE_NFX_ARP_DISTANCE, /* -24..24 */
  LE_NFX_ARP_VELOCITY, /* 0/1: velocities go to TARGET over DECAY */
  LE_NFX_ARP_VELOCITY_RESTART, /* 0/1: and again each time the pattern starts again */
  LE_NFX_ARP_DECAY,    /* 10..60000 ms */
  LE_NFX_ARP_TARGET,   /* 0..127 */
  LE_NFX_ARP_FEWER_OCTAVES, /* 0/1: random never moves a key the last of OCTAVES */
  LE_NFX_ARP_PARAMS
} le_nfx_arp_param;

/* Gives every key the same length. */
typedef enum le_nfx_length_param {
  LE_NFX_LENGTH_TRIGGER = 0, /* it plays when a key is 0 struck, 1 let go */
  LE_NFX_LENGTH_LATCH,     /* 0/1: until the first key after all were let go */
  LE_NFX_LENGTH_SYNC,      /* 0/1: BEATS, not TIME, says how long */
  LE_NFX_LENGTH_BEATS,     /* 1/16 to 1 quarter notes, 1..9; 0: no notes */
  LE_NFX_LENGTH_TIME,      /* 10..60000 ms */
  LE_NFX_LENGTH_GATE,      /* how much of it, 1..200 % */
  LE_NFX_LENGTH_BALANCE,   /* of a key let go: its velocity then, not when it was
                            * struck, 0..100 % */
  LE_NFX_LENGTH_DECAY,     /* softer the longer it was held, 10..60000 ms; the
                            * most: no softer */
  LE_NFX_LENGTH_KEY_SCALE, /* and high keys later, -1..1 */
  LE_NFX_LENGTH_PARAMS
} le_nfx_length_param;

/* Starts a rack for `slot`, dropping one begun and not committed. */
LE_EXPORT int32_t le_engine_begin_instrument_rack(le_engine* engine, int32_t slot);

/* Adds `chain` with its instrument's `values` (as
 * le_engine_set_instrument_device takes them; NULL: the defaults). Returns
 * its number, 0 or more, or an error (below). */
LE_EXPORT int32_t le_engine_add_rack_chain(le_engine* engine, int32_t slot,
                                           const le_inst_chain* chain, const float* values);

/* The effects chain `chain` plays through, its volume and pan last, as
 * le_engine_set_instrument_effects takes them. What it sends its returns is
 * what comes out of them. */
LE_EXPORT int32_t le_engine_set_rack_chain_effects(le_engine* engine, int32_t slot,
                                                   int32_t chain, const int32_t* effects,
                                                   int32_t count, const float* values,
                                                   const le_inst_fx_sound* sounds);

/* The note effects chain `chain`, no return, plays its notes through before
 * its instrument (LE_NOTE_FX_*, at most LE_NOTE_FX_MAX, in series; 0: none),
 * and every one's parameters, one effect after another, each clamped to its
 * range. */
LE_EXPORT int32_t le_engine_set_rack_chain_note_effects(le_engine* engine, int32_t slot,
                                                        int32_t chain, const int32_t* effects,
                                                        int32_t count, const float* values);

/* Hands the rack over: the audio thread takes it at the slot's next block, in
 * place of the one before, which fades out. A rack without chains plays
 * nothing, and lets the one before go.
 *
 * Each returns LE_OK, LE_ERR_INVALID (a bad slot, chain or value, no rack
 * begun: nothing changed), LE_ERR_CAPACITY (out of memory: nothing changed)
 * or LE_ERR_NOT_RUNNING before configure. */
LE_EXPORT int32_t le_engine_commit_instrument_rack(le_engine* engine, int32_t slot);

/* ---- Instrument MIDI routes (#1197 Part 2c) ---------------------------------
 * Which MIDI each instrument plays, from the ports of the shared input sink
 * (le_engine_attach_midi_input). Routing runs on the audio thread, in the
 * sink's drain: a Note Off (or Note On at velocity 0) releases every voice
 * that note started, on every instrument, before any table is read, so
 * editing a route never strands a held note; CC64 below 64 likewise removes
 * that port and channel's sustain everywhere. Otherwise each message goes to
 * every instrument it matches (layers), and channels and ranges make splits:
 *   - a remap matching the message's port, channel (0: any) and kind/number
 *     plays its notes (a chord with one identity) instead of the ordinary
 *     handling of that message on that instrument (so a remapped CC64 does
 *     not also sustain);
 *   - otherwise, with MIDI enabled and the port and channel matching: Note
 *     On within [low, high] plays the incoming note and velocity; CC64 >= 64
 *     sustains; CC1 sets modulation; pitch bend (two semitones) and channel
 *     pressure set expression.
 * A port whose capture is detached, replaced, lost or overran its ring
 * releases every voice it started, after the events queued before the loss
 * have been played; nothing from an old binding replays.
 *
 * A route can be `resting` (SEG-308): the instrument is not the one the
 * keyboard plays now. It starts no note, sustain or expression, and what it
 * already holds goes on until its own release, so changing the instrument
 * cuts nothing. Its wheels and pressure let go (a centred bend, a modulation
 * or pressure of 0) still reach it, and it starts from neutral expression
 * when it stops resting. */

#define LE_INST_MAX_REMAPS 32
#define LE_INST_REMAP_NOTES 8
#define LE_INST_REMAP_NOTE 0
#define LE_INST_REMAP_CC 1

typedef struct le_inst_remap {
  int32_t port;    /* 0..LE_MAX_MIDI_PORTS-1 */
  int32_t channel; /* 0: any, 1..16 */
  int32_t kind;    /* LE_INST_REMAP_NOTE or LE_INST_REMAP_CC */
  int32_t number;  /* the note or controller, 0..127 */
  int32_t count;   /* notes to play, 1..LE_INST_REMAP_NOTES */
  int32_t notes[LE_INST_REMAP_NOTES];
} le_inst_remap;

typedef struct le_inst_route {
  int32_t midi_enabled; /* 0/1: ordinary notes and controllers */
  int32_t resting;      /* 0/1: starts nothing; what it holds goes on */
  int32_t port;         /* 0..LE_MAX_MIDI_PORTS-1 */
  int32_t channel;      /* 0: any, 1..16 */
  int32_t low, high;    /* note range, 0 <= low <= high <= 127 */
  int32_t remap_count;  /* 0..LE_INST_MAX_REMAPS; remaps, like ordinary
                         * notes, need midi_enabled */
  le_inst_remap remaps[LE_INST_MAX_REMAPS];
} le_inst_route;

typedef struct le_inst_routes {
  le_inst_route inst[LE_MAX_INSTRUMENTS];
} le_inst_routes;

/* Publishes a complete routing table (copied; the caller keeps its own).
 * While the audio callback runs, a table is switched in at the next block
 * and acknowledged there; a second publish before that acknowledgement
 * returns LE_ERR_NOT_READY (retry on the next snapshot, latest wins). While
 * the engine is stopped the table switches at once. Returns LE_OK,
 * LE_ERR_INVALID (a field out of range), LE_ERR_NOT_READY or
 * LE_ERR_NOT_RUNNING. */
LE_EXPORT int32_t le_engine_set_instrument_routes(le_engine* engine,
                                                  const le_inst_routes* routes);

/* ---- Instrument synthesis catalogue (#1197) ------------------------------ *
 *
 * The nineteen Segno synthesis patches the instrument voices play (synth_voice.h,
 * synth_patch.c). The engine owns the definitions; the app reads them here and
 * keeps only presentation (names, art) keyed by the patch id, so a readout can
 * never drift from what the voice does. Pure reads of static tables: safe from
 * any thread, no engine handle. */

#define LE_SYNTH_PATCHES 19
#define LE_SYNTH_FAMILIES 7
#define LE_SYNTH_FAMILY_PARAMS 3
#define LE_SYNTH_ID_CHARS 24  /* patch id, NUL-terminated */
#define LE_SYNTH_KEY_CHARS 16 /* parameter key, NUL-terminated */

/* Instrument families, in catalogue order. */
typedef enum le_synth_family {
  LE_SYNTH_KEYS = 0,
  LE_SYNTH_ORGANS = 1,
  LE_SYNTH_SYNTHS = 2,
  LE_SYNTH_BASS = 3,
  LE_SYNTH_STRINGS = 4,
  LE_SYNTH_DRUMS = 5,
  LE_SYNTH_PERCUSSION = 6,
} le_synth_family;

/* The unit a family parameter's value is shown in. */
typedef enum le_synth_param_unit {
  LE_SYNTH_UNIT_PERCENT = 0,
  LE_SYNTH_UNIT_SECONDS = 1,
  LE_SYNTH_UNIT_HERTZ = 2,
} le_synth_param_unit;

/* One patch. `defaults` are the three family parameters on the 0..100 scale
 * every surface edits. */
typedef struct le_synth_patch_desc {
  char id[LE_SYNTH_ID_CHARS];
  int32_t family; /* le_synth_family */
  float defaults[LE_SYNTH_FAMILY_PARAMS];
} le_synth_patch_desc;

/* One family parameter. A setting v in 0..100 means
 *   at_min + (at_max - at_min) * v / 100            when exponential == 0,
 *   at_min * (at_max / at_min) ^ (v / 100)          when exponential == 1,
 * in `unit` (percent parameters map 0..100 to 0..100). The voice uses exactly
 * this value, with one exception kept from the reference: Drums' decay (d,
 * 0.08..2.48 s) sets each piece's hit length through the piece's own formula
 * (kick 0.15 + 0.55 d, snare and clap 0.08 + 0.3 d, hat 0.04 + 0.13 d), so
 * the readout names the kit's decay setting, not one hit's length. */
typedef struct le_synth_param_desc {
  char key[LE_SYNTH_KEY_CHARS];
  int32_t unit; /* le_synth_param_unit */
  float at_min;
  float at_max;
  int32_t exponential;
} le_synth_param_desc;

/* Number of patches (LE_SYNTH_PATCHES). */
LE_EXPORT int32_t le_synth_patch_count(void);

/* Fills *out with patch `index` (0..count-1). Returns LE_OK, or
 * LE_ERR_INVALID for a NULL `out` or an index out of range. */
LE_EXPORT int32_t le_synth_patch_info(int32_t index, le_synth_patch_desc* out);

/* Fills *out with parameter `param` (0..2) of `family`. Returns LE_OK, or
 * LE_ERR_INVALID for a NULL `out`, an unknown family or a parameter out of
 * range. */
LE_EXPORT int32_t le_synth_param_info(int32_t family, int32_t param,
                                      le_synth_param_desc* out);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_API_H */
