import 'dart:typed_data';

import 'package:segno_engine/src/audio_device.dart';
import 'package:segno_engine/src/audition.dart';
import 'package:segno_engine/src/backing.dart';
import 'package:segno_engine/src/bounce.dart';
import 'package:segno_engine/src/clock_sync.dart';
import 'package:segno_engine/src/engine_config.dart';
import 'package:segno_engine/src/engine_snapshot.dart';
import 'package:segno_engine/src/fx_recipe.dart';
import 'package:segno_engine/src/held_image.dart';
import 'package:segno_engine/src/history_entry.dart';
import 'package:segno_engine/src/instruments.dart';
import 'package:segno_engine/src/interface_inputs.dart';
import 'package:segno_engine/src/lane_cache.dart';
import 'package:segno_engine/src/loopback_info.dart';
import 'package:segno_engine/src/mix_settings.dart';
import 'package:segno_engine/src/output_fx_snapshot.dart';
import 'package:segno_engine/src/perf_target.dart';
import 'package:segno_engine/src/performance_render_progress.dart';
import 'package:segno_engine/src/plugin_descriptor.dart';
import 'package:segno_engine/src/recorded_rate.dart';
import 'package:segno_engine/src/selected_render.dart';
import 'package:segno_engine/src/synth_catalogue.dart';
import 'package:segno_engine/src/track_effect.dart';
import 'package:segno_engine/src/volume_space.dart';

/// [AudioEngine.measureLatencyPath]'s `input` for the interface's own
/// loopback channels rather than one physical input
/// (`LE_LATENCY_LOOPBACK_INPUT`).
const int latencyLoopbackInput = 0xFFFF;

/// Result of an [AudioEngine] operation.
///
/// Mirrors the native `le_result` enum.
enum EngineResult {
  /// The call succeeded.
  ok,

  /// A null handle or invalid argument was supplied.
  invalid,

  /// [AudioEngine.start] was called while already running.
  alreadyRunning,

  /// A call required a running engine but it was stopped.
  notRunning,

  /// The audio device failed to initialise or start.
  device,

  /// A plugin's bus topology is not a stereo (or mono-adaptable) effect —
  /// instrument / multi-bus / sidechain / wrong channel count (D-BUS). The
  /// insert is rejected with no partial slot created.
  unsupported,

  /// A requested allocation would exceed engine capacity (A6, D17): e.g. a
  /// track length preset that would not fit `max_loop_frames` even at the
  /// slowest possible tempo, or a tempo at which the loops would not.
  capacity,

  /// Recovering history would violate the current looper mode's loop lengths.
  /// The history remains available for recovery in Free mode.
  modeMismatch,

  /// History recovery must wait for a pending engine operation to settle.
  notReady,

  /// A punch-in on a reversed track: overdub is unavailable while Reverse is
  /// on (`LE_ERR_REVERSED`). Play, Stop, Mute, Fade and history stay available.
  reversed,

  /// A record or punch-in while Speed is not 1x, or a punch-in on a
  /// transposed track (`LE_ERR_TRANSFORMED`, #1179): capture never writes
  /// under playback it does not hear. Play, Stop, Mute, Fade and history stay
  /// available.
  transformed,

  /// An audio file over the 15-minute backing cap (`LE_ERR_TOO_LONG`, #1200).
  tooLong,

  /// The tracks selected for a render share no common cycle within the cap
  /// (`LE_ERR_NO_COMMON_CYCLE`); a chosen length is required.
  noCommonCycle,

  /// A render source's material changed after the render froze it
  /// (`LE_ERR_TRACKS_CHANGED`).
  tracksChanged,

  /// A note or sustain for an instrument slot with no patch
  /// (`LE_ERR_NO_INSTRUMENT`).
  noInstrument,

  /// A patch index this engine build does not define
  /// (`LE_ERR_UNKNOWN_PATCH`).
  unknownPatch,

  /// A reopen with [EngineConfig.keepMaterial] that would have cleared the
  /// recorded loops (`LE_ERR_WOULD_CLEAR`, #1270): nothing was cleared and
  /// the device is closed again.
  wouldClear,

  /// A tempo edit while an external MIDI clock owns the tempo
  /// (`LE_ERR_EXTERNAL_CLOCK`, #1228).
  externalClock,

  /// A change of the clock source while a track records, overdubs or is
  /// armed, or a count-in runs (`LE_ERR_SYNC_LOCKED`, #1228).
  syncLocked;

  /// Maps a native `le_result` integer to an [EngineResult].
  ///
  /// Unknown values map to [EngineResult.invalid].
  static EngineResult fromCode(int code) => switch (code) {
    0 => EngineResult.ok,
    -1 => EngineResult.invalid,
    -2 => EngineResult.alreadyRunning,
    -3 => EngineResult.notRunning,
    -4 => EngineResult.device,
    -5 => EngineResult.unsupported,
    -6 => EngineResult.capacity,
    -7 => EngineResult.modeMismatch,
    -8 => EngineResult.notReady,
    -9 => EngineResult.reversed,
    -10 => EngineResult.transformed,
    -12 => EngineResult.tooLong,
    -16 => EngineResult.noCommonCycle,
    -17 => EngineResult.tracksChanged,
    -14 => EngineResult.noInstrument,
    -15 => EngineResult.unknownPatch,
    -20 => EngineResult.externalClock,
    -21 => EngineResult.syncLocked,
    -22 => EngineResult.wouldClear,
    _ => EngineResult.invalid,
  };

  /// Whether this result represents success.
  bool get isOk => this == EngineResult.ok;
}

/// Queue admission of a checked request (Fade, Reverse, Speed, Transpose),
/// distinct
/// from the callback result of this exact request, read back with
/// [LooperTransport.readRequestResult].
typedef RequestAdmission = ({EngineResult result, int request});

/// One length edit of a track's material (#1168).
enum LengthEdit {
  /// Repeats the material: twice the length.
  doubled,

  /// Keeps the first half, `ceil(length / 2)` frames.
  firstHalf,

  /// Keeps the last half, `ceil(length / 2)` frames; an odd length's halves
  /// share the middle frame.
  lastHalf,
}

/// What [EngineLifecycle.reopen] did with the recorded material.
///
/// Mirrors the native `le_reopen_outcome`. [retained] and [retainedPartial]
/// keep the loops (the latter except the tracks named in the result's
/// `droppedTracks`); every `cleared*` value means the engine was reset exactly
/// as a fresh [EngineLifecycle.start] would have, and names why.
enum ReopenOutcome {
  /// Loops, history and Fade envelopes kept; content tracks come back stopped.
  retained,

  /// The device negotiated a different sample rate; no resampling is done.
  clearedRate,

  /// The requested loop cap differs from the buffers the material lives in.
  clearedCap,

  /// Retained, except the tracks in `droppedTracks`: a Clear, Undo, Redo,
  /// cancel or Session commit on them was still unapplied when the device was
  /// lost, so they come back empty; every other track keeps its loop.
  retainedPartial;

  /// Maps a native `le_reopen_outcome` integer to a [ReopenOutcome].
  ///
  /// Unknown values map to [clearedCap]: the conservative reading, since a
  /// caller that does not recognise the code must not assume the loops are
  /// still there, and a mismatched buffer shape is the nearest reason a
  /// library/bindings skew could stand for.
  static ReopenOutcome fromCode(int code) => switch (code) {
    0 => ReopenOutcome.retained,
    1 => ReopenOutcome.clearedRate,
    3 => ReopenOutcome.retainedPartial,
    _ => ReopenOutcome.clearedCap,
  };

  /// Whether any recorded material survived the reopen.
  bool get keepsMaterial =>
      this == ReopenOutcome.retained || this == ReopenOutcome.retainedPartial;
}

/// The result of [EngineLifecycle.reopen]: the call's [EngineResult], what
/// happened to the material once the open succeeded, and `droppedTracks`, a
/// bitmask (bit `t` = track `t`) of the tracks a
/// [ReopenOutcome.retainedPartial] reopen dropped (0 otherwise). `outcome` is
/// meaningful only when the engine
/// actually reached its settle step — on a failed open ([EngineResult.device]
/// with nothing changed) it reads [ReopenOutcome.retained] because the loops
/// are indeed still there. `openedRate` is the sample rate the device opened
/// at, or 0 when it did not open; on [EngineResult.wouldClear] it is the rate
/// the refused device would have run.
typedef ReopenResult = ({
  EngineResult result,
  ReopenOutcome outcome,
  int droppedTracks,
  int openedRate,
});

/// Thrown when an [AudioEngine] operation fails.
class EngineException implements Exception {
  /// Creates an [EngineException] from a failing [result].
  const new(this.result, [this.message]);

  /// The failing result code.
  final EngineResult result;

  /// An optional human-readable detail.
  final String? message;

  @override
  String toString() =>
      'EngineException(${result.name}${message != null ? ': $message' : ''})';
}

/// Device lifecycle + identity.
///
/// One role of the [AudioEngine] data-layer boundary. Consumers that only need
/// to open/close the device (or read its name/version) can depend on this slice
/// rather than the whole engine.
abstract interface class EngineLifecycle {
  /// A human-readable engine + miniaudio version string.
  String get version;

  /// The name of the active audio device, or an empty string when stopped.
  String get deviceName;

  /// Opens the default duplex device with [config] and starts the audio
  /// callback. Returns [EngineResult.ok] or an error code.
  EngineResult start(EngineConfig config);

  /// Stops and closes the audio device.
  EngineResult stop();

  /// Asks for [count] effects workers (0 to 3; 0, the default, runs the
  /// monitor chains on the audio callback) and, in [cores], where to run them:
  /// the callback's core first, then one per worker, -1 for "not pinned";
  /// null pins nothing (#1515). They start at once on a configured engine,
  /// otherwise with the next [start]; while the device runs the count is
  /// fixed ([EngineResult.alreadyRunning]). The output is the same with or
  /// without them; [EngineMetering.fxWorkersTelemetry] reports how many run.
  EngineResult setFxWorkers({required int count, List<int>? cores});

  /// Reopens the device after a loss WITHOUT discarding the recorded loops.
  ///
  /// Only valid on a stopped engine that was started before:
  /// [EngineResult.alreadyRunning] while running, [EngineResult.notRunning]
  /// when never started (a cold engine goes through [start]). At the same
  /// negotiated sample rate and loop cap the loops, history, multiples and
  /// Fade envelopes are kept and every content track comes back stopped at
  /// the loop head; a take still capturing at the loss is dropped (a first
  /// recording leaves its track empty, an in-progress overdub pass is
  /// reverted). A track whose Clear, Undo, Redo, cancel or Session commit the
  /// engine never applied is dropped the same way and reported in the
  /// result's `droppedTracks`; the other tracks keep their loops. Only a
  /// sample-rate or loop-cap change resets the whole engine as [start] would,
  /// and the result's `outcome` names why. Settings the caller replays after
  /// a start (routing, mix, FX, monitors, output gates) are reset either way.
  ///
  /// A failed open leaves everything as it was (retry later); a failed start
  /// returns [EngineResult.device] with the material already settled per the
  /// outcome.
  ReopenResult reopen(EngineConfig config);

  /// Releases the native engine. The instance must not be used afterwards.
  void dispose();
}

/// Read-only state: snapshots, metering, visualization, and device/latency
/// discovery. Everything here only reads engine state (the latency measurement
/// is triggered here but its result surfaces via [snapshot]).
abstract interface class EngineMetering {
  /// Reads the current lock-free [EngineSnapshot] published by the engine.
  EngineSnapshot snapshot();

  /// Whether queued engine edits have finished and their state is published.
  bool get commandsSettled;

  /// Reads the audio callback's self-measurement (native issue #722): how long
  /// each device callback took against its deadline, how far apart callbacks
  /// arrived, and how many real backend dropouts happened — in a whole-session
  /// window and a since-the-last-arm window.
  ///
  /// A separate pull rather than a field on [snapshot] **on purpose**: these
  /// counters change on every audio callback, so carrying them on the snapshot
  /// would make every projected state unequal to the last and defeat the
  /// render-rate dedupe that keeps an idle rig from rebuilding. Call it when a
  /// bench or a diagnostic screen asks — not on a frame timer.
  CallbackTelemetry callbackTelemetry();

  /// Reads the effects workers' telemetry (#1515): how many run, and how the
  /// rounds they share with the callback went. A diagnostic pull, like
  /// [callbackTelemetry]; the effects admission reads its `running`.
  FxWorkersTelemetry fxWorkersTelemetry();

  /// Arms the chromatic tuner on hardware [input], or disarms it with `-1`.
  ///
  /// The tuner taps the input BEFORE any lane or effect — the player is tuning
  /// the instrument, not the patch — and does not mute, gate, or otherwise
  /// touch the signal. Results ride the snapshot as [EngineSnapshot.tunerHz],
  /// [EngineSnapshot.tunerConfidence] and [EngineSnapshot.tunerInput].
  ///
  /// Detection is gated on the arm, so a disarmed tuner costs nothing: arm it
  /// when the tuner is on screen and disarm it when it leaves.
  EngineResult setTunerInput({required int input});

  /// Silences the live monitors of the inputs in [inputMask] (bit `c` =
  /// input `c`) for as long as the tuner stays armed (#1229): the foot
  /// Tuner's temporary mute of the input or pair being tuned.
  ///
  /// Owned by the tuner arm, not the monitor's persistent mute: the two are
  /// ORed and neither changes the other. Arm with [setTunerInput] first — a
  /// mask sent while disarmed is stored as `0`, and every [setTunerInput]
  /// clears it. Only monitoring changes: track capture and the detector still
  /// hear the input, and nothing is perf-logged. Mirrored on the snapshot as
  /// [EngineSnapshot.tunerMuteMask].
  EngineResult setTunerMute({required int inputMask});

  /// Detects a cable-free loopback capture path (PulseAudio monitor / virtual
  /// driver / backend built-in loopback) for auto-measuring latency. The result
  /// captures the digital round-trip only (see [LoopbackInfo]).
  LoopbackInfo detectLoopback();

  /// Enumerates the host's audio devices — playback (output) and capture
  /// (input) — each tagged with [AudioDevice.isInput] and
  /// [AudioDevice.isDefault]. Safe to call while the engine is running. Returns
  /// an empty list when enumeration fails.
  List<AudioDevice> enumerateDevices();

  /// Measures the round trip of one chosen path (#1270): a 10 ms burst at
  /// [amplitude] on hardware [output] only, timed on hardware [input] (or on
  /// the interface's loopback channels for [latencyLoopbackInput]). The
  /// states of this measurement carry [request] in
  /// [EngineSnapshot.latencyRequest], so the caller waits for its own result.
  /// The last state is not kept: a start publishes idle under the request,
  /// and a restored offset done under request 0, so a caller also treats idle
  /// under its own request, another request id once its own measuring has
  /// been seen, or the device leaving as the end of its measurement, and
  /// bounds the wait with its own timeout.
  /// [EngineResult.invalid] for an output or input the device has not got, or
  /// an amplitude outside (0, 0.5].
  EngineResult measureLatencyPath({
    required int output,
    required int input,
    required double amplitude,
    required int request,
  });

  /// Cancels the measurement [request] started ([LatencyState.cancelled]); a
  /// cancel for another request is ignored.
  EngineResult cancelLatency({required int request});

  /// Reads the loop waveform: peaks of the mixed output indexed by position
  /// across one master loop (index 0 = loop start), each in `0..1`. Pair with
  /// [EngineSnapshot.masterPositionFrames]/[EngineSnapshot.masterLengthFrames]
  /// for the playhead. Empty until a loop exists.
  Float32List readVisual();

  /// Like [readVisual] but for a single track's own contribution (its active
  /// lanes summed), for per-track waveform thumbnails. Per-lane waveforms are
  /// not exposed yet.
  Float32List readTrackVisual(int channel);

  /// Where the notes of [channel]'s loop were played and where they are heard
  /// (SEG-306), as pairs (played, heard) in `0..1` of the loop. Null while they
  /// are being looked for: asking starts that, so ask again.
  Float32List? readLoopNotes(int channel);
}

/// Per-track looper transport + recording-behaviour settings.
abstract interface class LooperTransport {
  /// Advances track [channel]: start recording, finalize the master loop, or
  /// toggle overdub depending on the current track state. When it begins an
  /// overdub it also captures the one-level undo snapshot.
  EngineResult record({int channel = 0});

  /// Records or arms with a frozen image, applied only at capture start.
  EngineResult recordWithImage(RecordImage image, {int channel = 0});

  /// Posts one atomic mix edit; confirmation is snapshot.mixRevision after
  /// commandsSettled, not merely the enqueue result.
  EngineResult setMix(EngineMixSettings settings);

  /// Queues a callback-owned toggle, with a full-travel duration in seconds.
  RequestAdmission toggleFade({required int channel, required double seconds});

  /// Queues a fade to full level ([fadeIn]) or to silence, with a full-travel
  /// duration in seconds. A track already there or on its way is left as it is.
  RequestAdmission fadeTo({
    required int channel,
    required bool fadeIn,
    required double seconds,
  });

  /// Installs a complete image bound to observed native material/lifetime.
  RequestAdmission installFade({
    required int channel,
    required FadeImage image,
  });

  /// Queues a callback-owned direction flip of track [channel]'s recorded
  /// material at its current position (Reverse, #1162). Refused for an empty
  /// or writing track, and [EngineResult.notReady] while an arm or Count-in
  /// launch is pending on it.
  RequestAdmission toggleReverse({required int channel});

  /// Installs an explicit direction (Session recall). Accepts an empty track
  /// that already holds imported material, before the commit.
  RequestAdmission installReverse({
    required int channel,
    required bool reversed,
  });

  /// Queues the global Speed (#1179): every recorded track reads at
  /// [factor] through its head, its pitch following; a request equal to the
  /// factor in force is accepted and changes nothing. [EngineResult.notReady]
  /// while any track records, overdubs, is armed or launching, or a count-in
  /// runs. While not [SpeedFactor.normal], [record] refuses a record or
  /// punch-in with [EngineResult.transformed].
  RequestAdmission setSpeed(SpeedFactor factor);

  /// Queues a Transpose step of track [channel] by [delta] semitones (+1 or
  /// -1, #1179): the track plays a pitch-shifted render of its own takes at
  /// unchanged timing. The render lands after a short settle plus its
  /// build time; until then the track plays dry and its
  /// [TrackSnapshot.transpose] reads `effective` 0. At +-12 the receipt is
  /// [EngineResult.capacity] and nothing changes. Refused like
  /// [toggleReverse]. While a track's pitch is not 0 and Transpose is not
  /// bypassed, [record] refuses a punch-in on it with
  /// [EngineResult.transformed].
  RequestAdmission transposeStep({required int channel, required int delta});

  /// Installs an explicit pitch, -12..12 semitones (Session recall). Accepts
  /// an empty track that already holds imported material, before the commit.
  RequestAdmission installTranspose({
    required int channel,
    required int semitones,
  });

  /// Bypasses every track's Transpose (dry, stored pitches kept) or restores
  /// it; admitted whenever the engine is configured.
  RequestAdmission setTransposeBypass({required bool bypassed});

  /// Queues a length edit of track [channel] (#1168): one recoverable history
  /// entry, applied by the callback with its image, length and clock in one
  /// block; the playhead keeps its phase. Refused before any change with
  /// [EngineResult.modeMismatch] when the length would not fit the looper
  /// mode (a track holding the rig's only content re-clocks it instead, at
  /// the same tempo, refused when that would leave a fractional bar count),
  /// [EngineResult.capacity] past the loop cap, [EngineResult.invalid] for a
  /// track that is not playing or stopped and [EngineResult.notReady] while
  /// it captures, drains or has an arm, launch or pending command.
  RequestAdmission editLength({required int channel, required LengthEdit edit});

  /// Sets the Follow tempo default every track inherits ([channel] null,
  /// [follow] required) or track [channel]'s override ([follow] null
  /// inherits), #1179. With content on a beat grid and a following track, a
  /// song-tempo change retimes the recorded tracks
  /// ([EngineSnapshot.tempoFollow]). Admitted whenever the engine is
  /// configured; [EngineResult.invalid] for a bad channel or a default
  /// without a value.
  RequestAdmission setFollowTempo({int? channel, bool? follow});

  /// Sets the Pitch default ([channel] null, [mode] required) or track
  /// [channel]'s override ([mode] null inherits), #1179: what a retime does
  /// to a following track's pitch. Admitted like [setFollowTempo].
  RequestAdmission setPitchMode({int? channel, PitchMode? mode});

  /// Sets the Quantize default ([channel] null, [value] required) or track
  /// [channel]'s own ([value] null inherits), SEG-306: the notes of a recorded
  /// loop move onto the beat, the take kept. A corrected copy is rendered in
  /// the background and [TrackSnapshot.loopQuantizeState] says when it sounds.
  /// Admitted like [setFollowTempo]; [EngineResult.invalid] also for an amount
  /// outside 0 to 100.
  RequestAdmission setLoopQuantize({int? channel, LoopQuantize? value});

  /// Plays every track as recorded, its Quantize setting kept, or corrected
  /// again (SEG-306).
  RequestAdmission setLoopQuantizeBypass({required bool bypassed});

  /// Consumes a completed Fade, Reverse, Speed, Transpose, length, Follow
  /// tempo, Pitch or Quantize callback result; null means still pending.
  EngineResult? readRequestResult(int request);

  /// Halts track [channel]'s playback, retaining the loop buffer.
  EngineResult stopTrack({int channel = 0});

  /// Stops track [channel] alone (SEG-201): now, at the end of its pass, or
  /// after fading out over [fadeSeconds]. The track's own Fade comes back
  /// once it is silent. A second call while the stop waits stops it now, and
  /// [play] calls the stop off. A capture ends first, on its record-timing
  /// grid when it has one. [last] says no other track is heard: a stop that
  /// lands at once then stops everything. Sync's running primary track always
  /// takes the others along.
  EngineResult stopTrackWhen(
    TrackStop when, {
    int channel = 0,
    double fadeSeconds = 0,
    bool last = false,
  });

  /// The Rec-mode Stop's mute (#1773): the next mute of each of track
  /// [channel]'s lanes, when it lands on the stopped track and the lane was
  /// unmuted, lets the Post tail the Stop set ringing drain. The track reads
  /// muted; the tail is gated once the track runs again. Send it before the
  /// Stop and the mute.
  ///
  /// It reserves command room for itself and the [following] commands sent
  /// right after it (the stops and the lane mutes):
  /// [EngineResult.notReady], with nothing sent, when they would not all
  /// fit, so the caller refuses the whole Stop instead of applying half.
  EngineResult spareTail({int channel = 0, int following = 0});

  /// Resumes playback of track [channel]. With [aligned] the track plays from
  /// its own beginning, and waits for the shared loop's next top while that
  /// loop runs (SEG-201); a second call while it waits calls the start off.
  EngineResult play({int channel = 0, bool aligned = false});

  /// Erases track [channel] (and resets the master loop if all tracks empty).
  ///
  /// Destructive: the take is gone. This is the session-load / internal-reset
  /// clear — for a clear the user can take back, see [clearUndoable].
  EngineResult clear({int channel = 0});

  /// Erases track [channel], leaving a restore point: the next [undo] puts the
  /// take back — content, length, state, mutes, and the master loop if this
  /// clear reset it — with the erased take's overdub layers still peelable
  /// beneath it. [redo] then re-clears.
  ///
  /// The restore point is an offer, not a promise: it is dropped when a fresh
  /// recording on this track overwrites the take, and when a fresh recording
  /// anywhere redefines the master loop the take was cut against. Ask
  /// [undoRestoresClear] rather than assuming it survived.
  EngineResult clearUndoable({int channel = 0});

  /// Whether the next [undo] on [channel] would restore a cleared take rather
  /// than peel an overdub layer or empty the track.
  ///
  /// For callers that must put back state the engine does not own (a take's FX
  /// chains, say). Ask BEFORE undoing — afterwards the answer describes the
  /// next tap, not the one just made. Prefer this to comparing engine
  /// snapshots across the call: a snapshot publishes the audio thread's
  /// state, which does not flip until it applies the restore, so
  /// before/after inference races. This answer is exact when it returns.
  bool undoRestoresClear({int channel = 0});

  /// Whether the next [redo] on [channel] re-applies a clear an undo took
  /// back, rather than re-stacking a layer or resurrecting an emptied track.
  /// The redo twin of [undoRestoresClear], for the same host bookkeeping.
  bool redoReclears({int channel = 0});

  /// Whether a user clear on a capturing [channel] froze the take and its
  /// restore point is still to be filed: [undoRestoresClear] answers `true`
  /// once the audio thread's report lands. A host grouping clears asks this
  /// beside [undoRestoresClear] to know which tracks the clear can give back.
  bool clearRestorePending({int channel = 0});

  /// Whether a command that empties [channel] (a clear, an undo of its only
  /// take) is posted and not applied yet: the snapshot still shows the take.
  bool emptyPending({int channel = 0});

  /// Checks whether the selected tracks can recover history in the current
  /// looper mode without consuming it. [channels] is a track bitmask; [redo]
  /// selects redo rather than undo. Grouped operations check their full mask
  /// before changing any track, then apply in ascending channel order.
  ///
  /// Returns [EngineResult.modeMismatch] for incompatible recovered lengths,
  /// or [EngineResult.notReady] while a pending operation prevents a decision.
  /// A refused operation leaves the history available for a later retry.
  EngineResult historyModeGate({required int channels, required bool redo});

  /// Removes the most recent overdub layer on track [channel] (multi-level).
  ///
  /// Past the base layer the track empties (redo-ably); on a track cleared via
  /// [clearUndoable] this restores the take instead — see [undoRestoresClear].
  EngineResult undo({int channel = 0});

  /// Re-applies the most recently undone overdub layer on track [channel].
  EngineResult redo({int channel = 0});

  /// Removes the newest overdub layer on track [channel] as one history
  /// entry: the pre-pass image becomes live, the removed image is kept for
  /// [undo], and the redo branch is dropped. Never touches the original take.
  ///
  /// Synchronous like [undo]. [EngineResult.invalid] when no overdub layer
  /// can be peeled (none remain, the track is empty or cleared, or the newest
  /// edit is not an overdub); [EngineResult.notReady] while the track
  /// captures, drains a layer, or has a pending state command, cancel, Clear
  /// report or Count-in launch. Nothing is queued or mutated on refusal.
  EngineResult peel({int channel = 0});

  /// Sets the record-offset latency compensation in frames (clamped `>= 0`).
  EngineResult setRecordOffset(int frames);

  /// Queues one complete recording timing vector. [editMask] identifies
  /// ordinary scopes (default bit zero, tracks bits one through eight).
  /// Acceptance is published by the callback with a new even receipt.
  EngineResult setRecordTimingSettings({
    required RecordTiming defaultTiming,
    required GridDivision rememberedDivision,
    required Map<int, RecordTiming> trackOverrides,
    required int editMask,
  });

  /// Cancels track [channel]'s pending record arm, whatever armed it (the
  /// quantized loop-top arm, the signal-triggered one, or a Song or Band
  /// Record waiting for the handoff), or its stopped Count-in launch. This
  /// cancellation also reaches an earlier queued request that has not
  /// appeared in a snapshot yet.
  /// It preserves ordinary playback/capture and older audio.
  ///
  /// The UNCONDITIONAL cancel, distinct from [record]: a record press only
  /// cancels an arm whose trigger it owns, and only while the conditions that
  /// created the arm still hold — with the transport parked it starts a
  /// capture instead. Callers that mean "nothing may fire later" want this.
  EngineResult cancelArm({required int channel});

  /// Cancels the shared Count-in cohort, otherwise finishes an actual cursor
  /// capture using Record timing. Never starts a new capture from stale state.
  EngineResult stopRecordControl({required int channel});

  /// The Rec-mode Stop of the only audible loop (#1782): [stopRecordControl],
  /// then the transport parks and the mutes sent after it let track
  /// [channel]'s Post tail ring out, as [spareTail] does. A playing track
  /// parks now, and so does an overdub that ends at once. An overdub whose
  /// end Record timing quantizes runs to that grid end and parks there; until
  /// then its mute waits for the park, and a second call keeps the arm.
  ///
  /// Reserves command room for itself and the [following] commands sent
  /// right after it (the lane mutes): [EngineResult.notReady], with nothing
  /// sent, when they would not all fit.
  EngineResult stopRecordPark({required int channel, int following = 0});

  /// Cancels only shared Count-in launches and their one-drain grace.
  /// Ordinary grid/Sound arms and older captures remain untouched.
  EngineResult cancelCountIn();

  /// Finalizes track [channel]'s live NON-defining recording take NOW,
  /// unconditionally — [cancelArm]'s counterpart for the LIVE take (#405):
  /// cancelArm kills the pending (an arm that has not fired), this kills the
  /// live (a take already capturing). The finalize is exactly a quantize-off
  /// [record] press's — never off-grid: the length rounds up to whole base
  /// loops and the unfilled tail stays silence — but it skips the quantize
  /// deferral, the auto-record arm toggle, and the shared arm machinery
  /// entirely, so it can neither arm a take nor cancel anyone else's arm,
  /// and it never continues into overdub (the take settles to playing).
  ///
  /// Refuses unless the track holds a live non-defining recording take with
  /// no live pending arm. In particular the DEFINING take — the one
  /// establishing the loop length — is refused: ending it would let this
  /// call set the session's bar length mid-gesture, so it keeps running and
  /// the caller must treat the refusal as "the capture survives". Pending
  /// launches are canceled explicitly with [cancelArm].
  EngineResult finalizeTake({required int channel});

  /// Sets the second-press "rec/dub" mode: when enabled, finalizing a recording
  /// with a record press continues into overdub instead of playback. A take
  /// whose length is already set plays: a later take in Multi, or a primary
  /// recorded again beside another loop.
  EngineResult setRecDub({required bool enabled});

  /// Sets whether a free first take's close snaps to the take's own beat
  /// (SEG-226), off until set: a press within a third of a beat (and
  /// 300 ms) of a whole beat count closes the loop on it, a late one
  /// playing on in time and an early one recording up to it.
  /// [TrackSnapshot.takeSnaps] counts each snapped close.
  EngineResult setTakeSnap({required bool enabled});

  /// Sets track [channel]'s overdub feedback override: `null` inherits the
  /// global [setOverdubFeedback], otherwise the coefficient (clamped to
  /// `0..1`) for this track's overdub passes. Live: a change during a pass
  /// ramps at the write head over ~10 ms instead of stepping.
  EngineResult setTrackOverdubFeedback({
    required int channel,
    required double? feedback,
  });

  /// Sets the overdub [feedback] coefficient (clamped by the engine to `0..1`,
  /// default `1.0`). While a track is overdubbing, its existing content is
  /// scaled by this before the new layer is summed in: `1.0` is the classic
  /// additive overdub (layers persist and can build toward clipping); below
  /// `1.0` decays older layers each pass so the loop self-limits. Plain
  /// playback is untouched.
  EngineResult setOverdubFeedback(double feedback);
}

/// Per-lane channel routing, volume, mute and pan (a track's recordable
/// lanes), plus the per-track solo and the per-input capture trim beside them
/// (accepted design, slice 3: the Mixer's facts).
abstract interface class EngineRouting {
  /// Prepares inactive buffers and queues a callback-owned count change.
  /// The count is clamped to the native lane range. Success means accepted;
  /// await [EngineMetering.commandsSettled] before importing or relying on
  /// the new count. Recoverable lanes cannot be removed. User routing uses
  /// [EngineMixSettings] so every lane change belongs to one transaction.
  EngineResult setLaneCount({required int channel, required int count});

  /// Sets lane [lane] of track [channel]'s playback gain, clamped to
  /// `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above unity).
  EngineResult setLaneVolume(double volume, {int channel = 0, int lane = 0});

  /// Mutes or unmutes lane [lane] of track [channel]. [byStop] marks the mute
  /// as the one Stop in Record mode sends: it silences the loop, and an input
  /// heard through the track's effects
  /// ([EffectsControl.setTrackMonitorThrough]) goes on being heard. A lane
  /// that is muted already does not take the mark.
  EngineResult setLaneMute({
    required bool muted,
    int channel = 0,
    int lane = 0,
    bool byStop = false,
  });

  /// Sets lane [lane] of track [channel]'s pan: `-1` is hard left, `1` hard
  /// right, `0` centre (clamped by the engine). A lane's output is a stereo
  /// pair; the pan scales that pair with a unity-centre balance law before it
  /// is placed on the lane's first two masked outputs: the near side stays at
  /// unity and the far side falls on a quarter-sine
  /// (`left = cos(max(pan, 0) * pi/2)`, `right = cos(max(-pan, 0) * pi/2)`).
  /// Centre therefore leaves the pair bit-identical to a lane that was never
  /// panned, and hard left is the left output alone. On a single masked
  /// output the pan is a plain attenuation of the mid. Reset to centre by a
  /// (re)start, like volume; the caller remembers and re-applies it.
  EngineResult setLanePan({required double pan, int channel = 0, int lane = 0});

  /// Solos or un-solos track [channel]. While any track is soloed, only
  /// soloed tracks route to the outputs; every other track keeps playing (its
  /// chain runs and its dry meters keep reading) but sends nothing, exactly as
  /// a muted lane does. Independent of mute: a soloed muted track is still
  /// silent, and clearing every solo leaves the mutes as they were. Monitors
  /// are not tracks and are unaffected. Reset by a (re)start.
  EngineResult setTrackSolo({required int channel, required bool solo});

  /// Sets hardware input [input]'s capture trim: a linear [gain] (default
  /// `1`, clamped by the engine to `0..LE_MAX_INPUT_TRIM`, +12 dB) applied to
  /// the sample a lane RECORDS from that input and to nothing else. The
  /// monitor path, the input meters, the clip detector, the sound-activated
  /// trigger and the tuner all read the untrimmed input. A direct store, so it
  /// works while stopped and takes effect on the next block; reset to `1` by
  /// a (re)start.
  EngineResult setInputTrim({required int input, required double gain});

  /// Routes lane [lane] of track [channel] to record from hardware input
  /// [inputChannel] (`-1` = record nothing). Each lane records exactly one
  /// input into its own clean mono buffer (no averaging). Inputs beyond the
  /// negotiated range or loopback-excluded record silence.
  EngineResult setLaneInput({
    required int channel,
    required int lane,
    required int inputChannel,
  });

  /// Routes lane [lane] of track [channel]'s playback to the output channels
  /// set in [mask] (a bitmask; bit c => hardware output channel c). Bits beyond
  /// the negotiated output-channel range are ignored.
  EngineResult setLaneOutput({
    required int channel,
    required int lane,
    required int mask,
  });
}

/// The tempo grid, tap tempo, loop↔tempo sync, musical quantize granularity,
/// and the click (metronome) + count-in built on it (plan §Architecture
/// 1–3; index `2026-07-22-feat-tempo-aware-looper-modes-plan.md`).
///
/// TEMPO LOCK (D6): while any track has content AND a grid exists ([setTempo]
/// / [setTimeSignature] / [tapTempo] are accepted by the engine but IGNORED
/// (a no-op on the published state) — only clearing every track releases the
/// lock. A [TempoSource.manual] or [TempoSource.tapped] tempo survives the
/// clear; a [TempoSource.derived] one goes with the loop that produced it
/// (SEG-117), and comes back if the clear is undone.
///
/// With every setting at its grid-off default (no tempo ever set, quantize
/// div off, click mode off, count-in `0`) the engine behaves exactly like the
/// tempo-free build — this whole interface is additive.
abstract interface class TempoControl {
  /// Sets the tempo in denominator-note beats per minute, clamped by the
  /// engine to `30..300`. Sets [EngineSnapshot.tempoSource] to
  /// [TempoSource.manual] (last writer wins). Ignored while the tempo is
  /// locked (see the class doc).
  EngineResult setTempo(double bpm);

  /// Restores an internal session tempo, including an unset grid, while no
  /// track is playing, recording or armed. Preserves the saved tempo origin.
  EngineResult restoreTempo({required double bpm, required TempoSource source});

  /// Clears the tempo (#1653): `0` BPM, [TempoSource.none] and no bar grid,
  /// so the next defining loop sets it again. Refused with
  /// [EngineResult.notReady] exactly while the tempo is locked (see the
  /// class doc; a running count-in locks it too) or a record is armed,
  /// launching or not yet applied. The engine rechecks the lock before it
  /// applies.
  EngineResult clearTempo();

  /// Reads the master loop as twice ([double]) or half its bars, keeping the
  /// audio (#1936): the derived tempo doubles or halves with them and is the
  /// recorded tempo from then on, so nothing retimes. The engine applies it
  /// only to a tempo derived from the loop and not retimed since, with no
  /// take recording and no external clock, in a mode with one shared loop;
  /// halving needs an even bar count and the tempo must stay in range.
  /// Otherwise the loop is left as it is; the answer is [EngineResult.ok]
  /// once the request is queued.
  EngineResult scaleLoopBars({required bool double});

  /// Sets the time signature to [num]/[den]. Only the 17 Sheeran-verified
  /// signatures are valid — `num` 2..7 for `den == 4`, `num` 5..15 for
  /// `den == 8` — anything else returns [EngineResult.invalid] without
  /// applying. Ignored while the tempo is locked.
  EngineResult setTimeSignature(int num, int den);

  /// Registers a tap; two taps set the tempo from their interval (an
  /// interval outside the `30..300` BPM window is ignored, so a stale first
  /// tap never yields an absurd tempo). Sets [EngineSnapshot.tempoSource] to
  /// [TempoSource.tapped] on success; taps are ignored entirely while the
  /// tempo is locked.
  EngineResult tapTempo();

  /// Enables/disables loop↔grid sync (default on). When [on], finalizing the
  /// DEFINING loop establishes the grid relationship: with a tempo already
  /// set, the loop is counted in whole beats of the existing grid and the
  /// tempo is untouched; with no tempo set, a tempo is derived from the loop
  /// (D7) and [EngineSnapshot.tempoSource] becomes [TempoSource.derived].
  /// The loop's audio length is never altered either way. When off, the loop
  /// stays free-form ([EngineSnapshot.loopBars] `0`, tempo untouched) — the
  /// tempo-free behavior.
  EngineResult setSyncTempo({required bool on});

  /// Sets the click's audibility mode: WHEN the click voice sounds. WHERE it
  /// sounds is [setClickOutput] (default no outputs). Default
  /// [ClickMode.off]. Actual recording/overdubbing refuses; arms remain editable.
  /// Enqueue success is not acceptance: acquire `commandsSettled`, then read
  /// the exact snapshot mode/revision/result synchronously before posting
  /// another mode request. Same-value requests also produce a new receipt.
  EngineResult setClickMode(ClickMode mode);

  /// Routes the click to the output channels set in [mask] (a bitmask; bit c
  /// => hardware output channel c). Default `0`: the click sounds on no
  /// outputs until explicitly routed.
  EngineResult setClickOutput(int mask);

  /// Sets the click [volume], clamped by the engine to `0..LE_MAX_GAIN`
  /// (default `1.0`). This is the click's only gain stage — master gain and
  /// the limiter never touch it.
  EngineResult setClickVolume(double volume);

  /// Enqueues one coherent recording-start pair with distinct edit semantics.
  ///
  /// Confirm [EngineMetering.commandsSettled] before synchronously reading
  /// the snapshot's new receipt. No competing pair writer may run between
  /// those reads.
  EngineResult setRecordStartSettings({
    required int countInBars,
    required bool soundStart,
    required RecordStartEditKind editKind,
  });

  /// Sets track [channel]'s length preset (A6, D17): `0` = AUTO, or `1..64`
  /// to fix the DEFINING (first/master) recording to [bars] bars. A later
  /// track's length follows the looper mode.
  ///
  /// Implements the manual's preset × click-mode matrix
  /// (`song-mode-spec.md` §1):
  ///  * AUTO + click off: tempo AND bar count are both derived from the
  ///    recording (unchanged D7 behavior).
  ///  * AUTO + click on: only the bar count is derived; an already-set tempo
  ///    is never re-derived. With no tempo set, this falls back to deriving
  ///    both — the same as click off.
  ///  * N bars + click off: the tempo is derived from recorded length ÷ N —
  ///    UNCONDITIONALLY, even over an existing tempo (distinct from AUTO's
  ///    D7 "never re-derive" precedence, per the manual's explicit rule for
  ///    this preset).
  ///  * N bars + click on: requires a tempo already set when recording
  ///    begins; the recording then auto-finishes into overdub at exactly N
  ///    bars. An early record press disarms the preset (closes normally,
  ///    like AUTO). With no tempo set at record start, this degrades to the
  ///    N-bars + click-off behavior (documented A6 judgment call).
  ///
  /// The loop's audio length is never altered in any case. Requires
  /// [setSyncTempo] on; with sync off the preset is dormant. A change on an
  /// already-recorded track is inert until the track is cleared and
  /// re-recorded.
  ///
  /// Returns [EngineResult.invalid] for a bad channel/bars, or a capacity
  /// error when [bars] at the current signature and the slowest possible
  /// tempo (30 BPM) would exceed engine capacity — checked before recording
  /// starts.
  EngineResult setTrackLengthPreset({required int channel, required int bars});

  /// Sets future-recording lengths for every configured track in one command.
  /// [bars] must have exactly one value per track, each in `0..64`.
  /// Validation or queue refusal leaves every preset unchanged.
  EngineResult setTrackLengthPresets(List<int> bars);
}

/// The five-mode architectural looper axis (plan §Architecture 2, decision
/// D4; `2026-07-22-feat-tempo-aware-looper-modes-plan.md`) — Multi (default,
/// today's independent-per-track behavior), Sync, Song, Band, and Free. A
/// SEPARATE interface from [TempoControl] because it is a different axis
/// entirely (which of five architectural modes the looper runs in, not
/// tempo/click/quantize state), matching this file's interface-segregation
/// convention.
///
/// MODE CHANGES WITH CONTENT (accepted design, slice 2): a change applies
/// when the recorded spans fit the target — Multi needs takes of one length,
/// Sync and Band 1/2, 1, 2 or 4 times the primary, Song and Free take
/// anything — and nothing is capturing or waiting on an armed action. Takes
/// from different tempos that follow the song compare in loops, not frames,
/// and Multi, Sync and Band keep the tempo across the switch (SEG-209).
/// Playing loops are stopped ahead of the switch; stopped loops stay stopped.
/// No take is trimmed, repeated, stretched or padded to fit. Ask
/// [looperModeGate] first: [LooperModeGate.playing] is what a "stop loops
/// and switch" confirmation stands for, the other refusals name their reason.
///
/// This is a DIFFERENT axis from the looper feature's own `InteractionMode`
/// (record/mute — what a track press does); the two must never be confused.
///
/// Grew in B5c (as anticipated) to also carry [crownPrimary] and
/// [setOneShot]: both are persistent, mode-adjacent per-session/per-track
/// designations (crown: D18; One Shot: song-mode-spec.md §2) rather than
/// tempo-grid state, so they belong here alongside [setLooperMode] rather
/// than in [TempoControl].
abstract interface class LooperModeControl {
  /// What [setLooperMode] would do with [mode] right now (see the class doc).
  /// [LooperModeGate.open] for the current mode.
  LooperModeGate looperModeGate(LooperMode mode);

  /// The channels to clear so that the recorded spans fit [mode], lowest
  /// first: the fewest that do it. Empty when the spans fit, when nothing is
  /// recorded, and for Song and Free. Of two clearings of the same size,
  /// Sync and Band keep the timing track; otherwise the lowest-numbered
  /// track the two disagree on is kept. It only measures.
  List<int> looperModeUnfit(LooperMode mode);

  /// Sets the looper mode. Refused with [EngineResult.invalid] while
  /// [looperModeGate] reads capturing, queued or spans; stops every playing
  /// track first when it reads playing; a no-op for the current mode.
  EngineResult setLooperMode(LooperMode mode);

  /// Atomically switches mode, stops playing loops when needed, and sets the
  /// future-recording lengths for every configured track. The same mode gate
  /// applies as [setLooperMode]. The vector follows
  /// [TempoControl.setTrackLengthPresets].
  /// A refusal, including callback gate rejection, changes none of these.
  EngineResult setLooperModeWithPresets(LooperMode mode, List<int> bars);

  /// What [crownPrimary] would do with [channel] right now: the same answers
  /// as [looperModeGate]. [LooperModeGate.spans] when another take is not
  /// half, one, two or four times this one, or this one holds a fraction of
  /// a beat; [LooperModeGate.open] for today's timing track, for a track
  /// with no take, and outside Sync and Band.
  LooperModeGate timingTrackGate({required int channel});

  /// Crowns [channel] the primary track (Sync/Band, D18). Accepted in every
  /// looper mode, though it is inert outside Sync/Band. There, a track with a
  /// take becomes the shared loop: playing tracks stop and stay stopped,
  /// every take keeps its audio and length, and the tempo stays. Refused with
  /// [EngineResult.invalid] while [timingTrackGate] reads capturing, queued
  /// or spans. Persists through a track clear/undo-to-empty and
  /// across mode switches; only an explicit re-crown moves it (no
  /// auto-reassignment, and no "un-crown" call exists — see
  /// [EngineSnapshot.primaryTrack]'s doc for the `-1` = none sentinel).
  /// Returns [EngineResult.invalid] for an out-of-range channel.
  EngineResult crownPrimary({required int channel});

  /// Sets Band's rhythm tracks: bit n of [mask] marks track n. In Band they
  /// play together, and every other track is a section, one at a time. Takes
  /// effect at the next block, moves no take and starts or stops nothing.
  /// Kept across a restart and a clear; the default is track 0.
  EngineResult setRhythmTracks({required int mask});

  /// Sets track [channel]'s One Shot flag (song-mode-spec.md §2): when
  /// [oneShot] is `true`, the track plays once and then stops instead of
  /// looping. Accepted in every looper mode and NOT gated by the D4 content
  /// lock — like [crownPrimary], it is a persistent per-track SETTING, not
  /// content. It is active in all five modes. Survives a track
  /// clear/undo-to-empty and a mode switch; a fresh (re)start of the engine
  /// resets it to `false` (see [TrackSnapshot.oneShot]'s doc). Returns
  /// [EngineResult.invalid] for an out-of-range channel.
  EngineResult setOneShot({required int channel, required bool oneShot});

  /// Applies the same playback choice to [channels] in one audio command.
  /// Bit n selects track n; zero and out-of-range bits are rejected.
  EngineResult setOneShotMask({required int channels, required bool oneShot});
}

/// Global master-output bus: post-mix gain and the peak limiter.
abstract interface class MasterBusControl {
  /// Sets the global master output [gain] (clamped by the engine to `0..1`),
  /// applied post-mix to the final output after all tracks, lanes, and monitor
  /// lanes have summed in. Unity (`1.0`) by default and after every fresh
  /// start; the current value is published in [EngineSnapshot.masterGain].
  EngineResult setMasterGain(double gain);

  /// Enables/disables the master peak limiter and sets its [ceiling] (clamped
  /// by the engine to `(0, 1]`, default `0.99`). Applied post master-gain, it
  /// keeps the summed output of all tracks, overdub layers, and monitoring from
  /// exceeding the ceiling and hard-clipping in the driver; below the ceiling
  /// it is transparent. Off by default and after every fresh start.
  EngineResult setLimiter({required bool enabled, double ceiling = 0.99});

  /// Turns hardware output [output] on/off as a routing target (the structural
  /// output gate). A disabled output is skipped in the mix fan-out regardless
  /// of any lane/monitor mask pointing at it, while the stored masks are left
  /// untouched — re-enabling restores the routing. Distinct from a level mute:
  /// it changes the routing graph, not a gain. All outputs are enabled by
  /// default; the current gate is in [EngineSnapshot.outputEnabledMask].
  EngineResult setOutputEnabled({required int output, required bool enabled});

  // ---- Output buses (slice 3b) ----
  //
  // Output bus [bus] is the stereo pair of hardware outputs `2 * bus` and
  // `2 * bus + 1` (a device with an odd channel count has a single-channel
  // last bus). Every source routed to those outputs (tracks, monitors, the
  // click) sums in first; then the bus runs its chain, its level, Mono or
  // balance, and its mute, before the global master gain and limiter. The
  // facts are published in [EngineSnapshot.outputLevels] and siblings, one
  // entry per bus the open device has ([EngineSnapshot.outputBusCount]).
  // Every setter takes effect on the next block, works while stopped, and
  // is reset to its default by a (re)start. [EngineResult.invalid] for a bus
  // outside `0..kMaxOutputBuses-1`.

  /// Sets output bus [bus]'s level (`0..1`, clamped, default `1`). Retained
  /// behind a mute.
  EngineResult setOutputLevel({required int bus, required double level});

  /// Mutes/unmutes output bus [bus] (default unmuted). The level and
  /// balance are retained.
  EngineResult setOutputMute({required int bus, required bool muted});

  /// Puts output bus [bus] in Mono (the averaged mix on both jacks, balance
  /// ignored while Mono) or back in Stereo (the retained balance applies).
  EngineResult setOutputMono({required int bus, required bool mono});

  /// Sets output bus [bus]'s balance (`-1..1`, clamped, default centre):
  /// the unity-centre law of [EngineRouting.setLanePan], the far jack exactly
  /// silent at full.
  EngineResult setOutputBalance({required int bus, required double balance});

  /// Cut all sound: every playing, recording or overdubbing track stops (a
  /// take in progress finalizes as a Stop would), a running count-in is
  /// cancelled, and every built-in chain's tail on every stage is cleared
  /// while the chain settings stay (a hosted plugin owns its own tail and
  /// keeps it). Monitors keep their preferences. Bumps
  /// [EngineSnapshot.tailResetRev].
  EngineResult cutSound();

  // ---- Output bus chains (slice 3b) ----
  //
  // One chain per destination, on everything summed onto that pair (tracks,
  // monitors and the click), run before the bus's level and the global
  // gain/limiter. Bus 0's chain is what the app calls the Master insert.
  // While EMPTY (the default) a bus is bit-identical to its chain never
  // having existed. FX kernels are strict stereo; a single-jack last bus
  // processes as l == r.

  /// Reads the actual armed capture chain, or current chain when unarmed.
  OutputFxSnapshot outputFxSnapshot({required int bus});

  /// Sets output bus [bus]'s chain entry [index] to [type].
  /// Changing the type resets DSP state and seeds default parameters.
  EngineResult setOutputFx({
    required int bus,
    required int index,
    required TrackEffectType type,
  });

  /// Sets output bus [bus]'s active chain length to [count]
  /// (`0..kTrackEffectMax`). Count 0 (empty) restores bit-identical output.
  EngineResult setOutputFxCount({required int bus, required int count});

  /// Sets parameter [param] (a cell its type reads; others are refused)
  /// of output bus [bus]'s
  /// chain entry [index] to [value] (clamped to `0..1`). A direct atomic
  /// publish — works whether or not the device is running.
  EngineResult setOutputFxParam({
    required int bus,
    required int index,
    required int param,
    required double value,
  });

  /// Enables/disables output bus [bus]'s chain entry [index] — same contract
  /// as [EffectsControl.setTrackFxEnabled] (works while stopped, click-free
  /// ramp, the tail drains rather than cutting, DSP reset on re-enable from
  /// a settled bypass, default enabled).
  EngineResult setOutputFxEnabled({
    required int bus,
    required int index,
    required bool enabled,
  });

  /// Enables/disables the WHOLE chain of output bus [bus] in one atomic flip
  /// without touching the per-entry flags — same contract as
  /// [EffectsControl.setTrackFxChainEnabled]. Default enabled.
  EngineResult setOutputFxChainEnabled({
    required int bus,
    required bool enabled,
  });

  // ---- the All tracks recorded-mix chain (slice 3e) ----
  //
  // The chain applied after the loop tracks are combined, and only them: live
  // monitoring, the click and the output chains all join after it, which is
  // what makes this stage different from an output chain. Its entries are
  // always Post — the stage processes a sum computed live, so it has no dry
  // original to print from.
  //
  // One chain, one DSP instance per output destination: since output
  // selection is per source, a track on Main and a track on Monitor are two
  // different recorded mixes, and one shared instance would send each track's
  // audio to the other's jacks.

  /// Sets the All tracks chain entry [index] (`0..kTrackEffectMax-1`) to
  /// [type], resetting that entry on every destination's instance.
  EngineResult setAllTracksFx({
    required int index,
    required TrackEffectType type,
  });

  /// Sets the All tracks chain's active length to [count]
  /// (`0..kTrackEffectMax`). Count 0 (empty) restores bit-identical output.
  EngineResult setAllTracksFxCount({required int count});

  /// Sets parameter [param] of the All tracks chain entry [index] to [value]
  /// (clamped to `0..1`). A direct atomic publish.
  EngineResult setAllTracksFxParam({
    required int index,
    required int param,
    required double value,
  });

  /// Enables/disables the All tracks chain entry [index] — the usual
  /// per-entry contract.
  EngineResult setAllTracksFxEnabled({
    required int index,
    required bool enabled,
  });

  /// Enables/disables the WHOLE All tracks chain, leaving the per-entry flags
  /// intact. Default enabled.
  EngineResult setAllTracksFxChainEnabled({required bool enabled});

  /// Sets the All tracks chain entry [index]'s channel handling and level —
  /// see [EffectsControl.setLaneFxChannels].
  EngineResult setAllTracksFxChannels({
    required int index,
    required FxChannels channels,
  });

  /// Sets track [channel]'s Track-stage chain entry [index]'s channel
  /// handling and level.
  EngineResult setTrackFxChannels({
    required int channel,
    required int index,
    required FxChannels channels,
  });

  /// Sets output bus [bus]'s chain entry [index]'s channel handling and level.
  EngineResult setOutputFxChannels({
    required int bus,
    required int index,
    required FxChannels channels,
  });
}

/// Per-lane (record-route) effect chains.
abstract interface class EffectsControl {
  /// Publishes one complete structural replacement at a callback boundary.
  EngineResult setFxRecipe({
    required FxOwner owner,
    required FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  });

  /// Last callback-applied recipe identity for this owner.
  int fxRecipeRevision({required FxOwner owner, int channel = 0, int lane = 0});

  /// Creates a detached host without changing an audible chain.
  PluginSlotHandle? preparePlugin({required String pluginId});

  /// Releases a detached host after refusal; admitted hosts belong to native.
  EngineResult discardPreparedPlugin(PluginSlotHandle slot);

  /// Stages a detached host parameter, refusing if its bounded queue is full.
  EngineResult preparePluginParam(
    PluginSlotHandle slot,
    int paramId,
    double value,
  );

  /// Sets chain entry [index] (`0..kTrackEffectMax-1`) on lane [lane] of track
  /// [channel] to [type]. Changing the type resets that entry's DSP state and
  /// seeds the type's default parameters. The chain is non-destructive and
  /// stageless — every active entry colors playback in order. This sets the
  /// entry's value only; use [setLaneFxCount] to control how many are active.
  EngineResult setLaneFx({
    required int channel,
    required int lane,
    required int index,
    required TrackEffectType type,
  });

  /// Sets the active chain length on lane [lane] of track [channel] to [count]
  /// (`0..kTrackEffectMax`): only entries `[0, count)` are processed, in order.
  ///
  /// [preCount] (`0..count`, clamped) splits that order. Entries
  /// `[0, preCount)` are Pre: the engine renders exactly them from the lane's
  /// dry recording and swaps the result in at a loop boundary, so they are
  /// heard as part of the take and a track Stop takes their tails with it.
  /// Entries `[preCount, count)` are Post: always live, and their tails drain
  /// past a Stop. The recording stays dry either way — the print is a rendered
  /// copy, never a write back into the take.
  EngineResult setLaneFxCount({
    required int channel,
    required int lane,
    required int count,
    int preCount = 0,
  });

  /// Sets lane [lane] of track [channel]'s chain entry [index]'s channel
  /// handling and level (slice 3e).
  ///
  /// The accepted design puts these around each instance: the input choice
  /// before its effects, the output choice and then the level after them. A
  /// bypassed entry passes the signal through exactly as it arrived — the
  /// choices belong to the entry, so they leave with it. This primitive
  /// validates the tuple before publishing its fields independently; it does
  /// not guarantee one callback observes the complete tuple at once. Submit
  /// a complete [setFxRecipe] for an atomic change to a running chain.
  EngineResult setLaneFxChannels({
    required int channel,
    required int lane,
    required int index,
    required FxChannels channels,
  });

  /// Sets monitor [input]'s chain entry [index]'s channel handling and level
  /// — see [setLaneFxChannels].
  EngineResult setMonitorInputFxChannels({
    required int input,
    required int index,
    required FxChannels channels,
  });

  /// Sets parameter [param] (a cell its type reads; others are refused)
  /// of chain entry [index]
  /// on lane [lane] of track [channel] to [value] (clamped to `0..1`). The
  /// parameter's meaning depends on the entry's effect type.
  EngineResult setLaneFxParam({
    required int channel,
    required int lane,
    required int index,
    required int param,
    required double value,
  });

  /// Enables/disables chain entry [index] on lane [lane] of track [channel]
  /// without losing its type or parameters. A direct atomic publish (no ring
  /// command), so it works whether or not the device is running. On the
  /// running audio thread the transition is a click-free ~5 ms dry/wet
  /// crossfade with NO tail spill on bypass: the disabled entry's wet output —
  /// tail included — fades out over the ramp, then the entry renders bit-exact
  /// passthrough. Re-enabling resets a built-in entry's DSP state, so stale
  /// tails never sound (a hosted plugin keeps its own state and its tail
  /// resumes). Entries default to enabled; an actual type change via
  /// [setLaneFx] re-seeds the flag to enabled, and a slot entering the active
  /// window via [setLaneFxCount] starts enabled.
  EngineResult setLaneFxEnabled({
    required int channel,
    required int lane,
    required int index,
    required bool enabled,
  });

  /// Enables/disables lane [lane] of track [channel]'s WHOLE effect chain in
  /// one atomic flip, without touching the per-entry flags (re-enabling
  /// restores them). Same contract as [setLaneFxEnabled]: works while stopped,
  /// click-free ~5 ms ramp, no tail spill on bypass, built-in DSP reset on
  /// re-enable.
  EngineResult setLaneFxChainEnabled({
    required int channel,
    required int lane,
    required bool enabled,
  });

  /// What lane [lane] of track [channel] plays (#1713): [LaneSource.heard],
  /// its heard image where the live take has one, or [LaneSource.clean], its
  /// clean take through its chain (a take whose effects were edited). A
  /// direct store that works while stopped; the switch crossfades over about
  /// 10 ms.
  EngineResult setLaneSource({
    required int channel,
    required int lane,
    required LaneSource source,
  });

  /// Gives lane [lane] of track [channel]'s live take a heard image that is
  /// its clean signal in both sides (what a take with no effects was heard
  /// as), so an overdub through the input's effects can be captured into it
  /// (#1713). [EngineResult.ok] when the take already has one;
  /// [EngineResult.notReady] while the track captures, drains a punch-out,
  /// edits its length or bounces, or while an earlier attach is in flight;
  /// [EngineResult.invalid] for a lane with no take.
  EngineResult heardAttach({required int channel, required int lane});

  /// An order-sensitive 64-bit fingerprint of lane [lane] of track [channel]'s
  /// PUBLISHED effect chain — its active entries' types plus (for built-ins)
  /// their parameter bits. For divergence detection only: the repository owns
  /// the chain and computes the identical hash over its cache, so a mismatch
  /// flags a cache-vs-engine drift. An empty / out-of-range chain hashes to the
  /// FNV-1a offset basis.
  int laneFxFingerprint({required int channel, required int lane});

  /// Every lane's Loop-stage wet-cache state, keyed by `(channel, lane)` —
  /// debug telemetry only (R27), never a signal-path fact (see
  /// [LaneCacheState]).
  ///
  /// One batched engine sweep: the native call drains events and runs a
  /// single scheduler pass for the WHOLE map, where reading lanes one at a
  /// time would run that drain per lane — 16-32 extra control-thread sweeps
  /// per poll on an 8-track rig (#418). Polling this also drives the cache
  /// forward, so it is still real work: gate it on somebody actually looking
  /// (`LooperRepository.cacheTelemetryEnabled` is that gate for the app).
  /// Returns an empty map when the engine cannot report (e.g. not
  /// configured).
  Map<(int, int), LaneCacheState> laneCacheStates();

  /// The state of track [channel]'s Transpose render (#1179):
  /// [LaneCacheState.gaveUp] when it does not fit the render memory or kept
  /// failing, so the track stays at its recorded pitch. The native call
  /// drains events, so ask only about a track that waits for its render.
  LaneCacheState transposeCacheState({required int channel});

  // ---- Track-stage (per-track stereo bus) chain (FX v3 part 1b) ----
  //
  // One chain per track, downstream of its per-lane chains. While EMPTY
  // (count 0 — the default) the engine's per-lane routing is bit-identical to
  // the chain never having existed. When non-empty, the track's audible lanes
  // sum into one stereo pair, the chain runs once per frame, and the wet
  // result routes via the UNION of those lanes' enabled output masks.
  // Topology keys off emptiness, not enabled: a disabled non-empty chain is
  // dry-through-the-bus, never a routing change. Track/Master chains sit
  // post-capture and do not affect record alignment
  // ([EngineSnapshot.fxAddedLatencyFrames] is unchanged by them).

  /// Sets Track-stage chain entry [index] (`0..kTrackEffectMax-1`) of track
  /// [channel] to [type]. Changing the type resets that entry's DSP state and
  /// seeds the type's default parameters; use [setTrackFxCount] to control how
  /// many entries are active.
  EngineResult setTrackFx({
    required int channel,
    required int index,
    required TrackEffectType type,
  });

  /// Sets track [channel]'s Track-stage active chain length to [count]
  /// (`0..kTrackEffectMax`). Count 0 (empty) restores the bit-identical
  /// per-lane routing path.
  ///
  /// [preCount] (`0..count`, clamped) splits that order the way a lane's
  /// does. Entries `[0, preCount)` are Pre: the engine renders them over the
  /// COMBINED material of the track's parts — each part's dry recording
  /// through that part's own chain, at its level, pan and mute, summed — and
  /// swaps the result in at the track's loop top. Entries `[preCount, count)`
  /// are Post: always live, tails draining past a Stop. The recordings stay
  /// dry; the render is a copy.
  EngineResult setTrackFxCount({
    required int channel,
    required int count,
    int preCount = 0,
  });

  /// Sets parameter [param] (a cell its type reads; others are refused)
  /// of track [channel]'s
  /// Track-stage chain entry [index] to [value] (clamped to `0..1`). A direct
  /// atomic publish — works whether or not the device is running.
  EngineResult setTrackFxParam({
    required int channel,
    required int index,
    required int param,
    required double value,
  });

  /// Enables/disables track [channel]'s Track-stage chain entry [index] — the
  /// bus twin of [setLaneFxEnabled], identical contract: works while stopped,
  /// click-free ~5 ms crossfade, no tail spill on bypass, built-in DSP reset
  /// on re-enable, default enabled, and an actual type change via [setTrackFx]
  /// re-seeds the flag to enabled.
  EngineResult setTrackFxEnabled({
    required int channel,
    required int index,
    required bool enabled,
  });

  /// Enables/disables track [channel]'s WHOLE Track-stage chain in one atomic
  /// flip without touching the per-entry flags — the bus twin of
  /// [setLaneFxChainEnabled], same contract. Disabling yields dry through the
  /// bus, NOT a return to per-lane routing; only emptying the chain does that.
  EngineResult setTrackFxChainEnabled({
    required int channel,
    required bool enabled,
  });

  /// Sets when the inputs track [channel] records are heard through its own
  /// effect chain (SEG-125). Recordings do not change. A direct store, reset
  /// to [MonitorThrough.off] by a (re)start.
  EngineResult setTrackMonitorThrough({
    required int channel,
    required MonitorThrough mode,
  });

  /// Sets the armed track for [MonitorThrough.armed]: the one selected in
  /// Record mode, null for none. A direct store, reset to none by a (re)start.
  EngineResult setArmedTrack(int? channel);
}

/// Per-input live monitoring: a single chain per hardware input — enable plus
/// the chain's routing/volume/mute/effects. The chain you monitor live is the
/// chain snapshot-copied onto a track lane when you record into that input.
abstract interface class MonitorControl {
  /// Enables or disables live monitoring of hardware input [input]. When
  /// enabled, the input's single chain routes the live signal per its output
  /// mask, volume, mute, and effects. The monitored signal is never recorded
  /// and is independent of any track's record/playback state; a loopback-
  /// excluded input is never monitored.
  EngineResult setMonitorInputEnabled({
    required int input,
    required bool enabled,
  });

  /// Tells the engine that [input] is monitored only while a track records it.
  /// It matters only for an input that a track with a [MonitorThrough] setting
  /// records: the engine then opens and closes it itself, instead of following
  /// [setMonitorInputEnabled]. A direct store, reset by a (re)start.
  EngineResult setMonitorWhileRecording({
    required int input,
    required bool enabled,
  });

  /// Routes monitor input [input]'s chain to the output channels set in [mask]
  /// (bit c => hardware output channel c).
  EngineResult setMonitorInputOutput({required int input, required int mask});

  /// Sets monitor input [input]'s output gain ([volume], clamped to
  /// `0..LE_MAX_GAIN`, i.e. 2.0/+6.02 dB headroom above unity). Defaults to
  /// `1.0` (unity).
  EngineResult setMonitorInputVolume({
    required int input,
    required double volume,
  });

  /// Mutes or unmutes monitor input [input]'s chain.
  EngineResult setMonitorInputMute({required int input, required bool muted});

  /// Sets monitor input [input]'s pan, `-1..1` (clamped by the engine): the
  /// same unity-centre balance law as [EngineRouting.setLanePan], applied to
  /// the monitor's stereo pair after its chain and gain.
  EngineResult setMonitorInputPan({required int input, required double pan});

  /// Sets chain entry [index] (`0..kTrackEffectMax-1`) on monitor input
  /// [input]'s chain to [type]. Changing the type resets that entry's DSP state
  /// and seeds the type's default parameters; use [setMonitorInputFxCount] to
  /// control how many entries are active.
  EngineResult setMonitorInputFx({
    required int input,
    required int index,
    required TrackEffectType type,
  });

  /// Sets monitor input [input]'s active chain length to [count]
  /// (`0..kTrackEffectMax`): only entries `[0, count)` are processed, in order.
  EngineResult setMonitorInputFxCount({required int input, required int count});

  /// Sets parameter [param] (a cell its type reads; others are refused)
  /// of monitor input
  /// [input]'s chain entry [index] to [value] (clamped to `0..1`). Its meaning
  /// depends on the entry's effect type.
  EngineResult setMonitorInputFxParam({
    required int input,
    required int index,
    required int param,
    required double value,
  });

  /// Enables/disables monitor input [input]'s chain entry [index] — the
  /// monitor twin of [EffectsControl.setLaneFxEnabled], with the identical
  /// contract: works while stopped, click-free ~5 ms crossfade, no tail spill
  /// on bypass, built-in DSP reset on re-enable, default enabled, and an
  /// actual type
  /// change via [setMonitorInputFx] re-seeds the flag to enabled.
  EngineResult setMonitorInputFxEnabled({
    required int input,
    required int index,
    required bool enabled,
  });

  /// Enables/disables monitor input [input]'s WHOLE chain in one atomic flip
  /// without touching the per-entry flags — the monitor twin of
  /// [EffectsControl.setLaneFxChainEnabled], same contract.
  EngineResult setMonitorInputFxChainEnabled({
    required int input,
    required bool enabled,
  });

  /// An order-sensitive 64-bit fingerprint of monitor input [input]'s PUBLISHED
  /// effect chain (see [EffectsControl.laneFxFingerprint]). For cache-vs-engine
  /// divergence detection only.
  int monitorFxFingerprint({required int input});
}

/// Session persistence: stem export/import and committing a restored session.
abstract interface class SessionIo {
  /// Copies track [channel]'s recorded mono loop PCM out for session export, or
  /// an empty list when the track is empty. Read-only — call when not
  /// capturing.
  Float32List exportTrack(int channel);

  /// Copies track [channel]'s lane [lane] recorded mono loop PCM out for
  /// session export, or an empty list for an empty lane or an out-of-range
  /// [channel]/[lane]. Equivalent to [exportTrack] for `lane == 0`, but reads
  /// any lane — read-only, call when not capturing.
  Float32List exportTrackLane(int channel, int lane);

  /// Loads mono [pcm] into the EMPTY track [channel] for a session restore.
  /// Pair with [commitSession] to establish the master with tracks stopped.
  /// Returns
  /// [EngineResult.invalid] if the track is not empty. Equivalent to
  /// [importTrackLane] with `lane == 0`.
  EngineResult importTrack(int channel, Float32List pcm);

  /// Loads mono [pcm] into lane [lane] of the EMPTY track [channel] for a
  /// multi-lane session restore — the import counterpart of [exportTrackLane].
  /// Importing a lane beyond the current active count activates it for
  /// playback. Import lane 0 first (it resets the track's redo/empty state),
  /// then each further lane, then [commitSession]. Returns
  /// [EngineResult.invalid] if the track is not empty.
  EngineResult importTrackLane(int channel, int lane, Float32List pcm);

  /// Copies track [channel]'s lane [lane] history image at [ordinal] out for
  /// session export, or an empty list for an empty layer / out-of-range
  /// argument. Ordinals run oldest→newest: `[0, undoCount)` are the undo
  /// snapshots, `undoCount` is the live buffer, then the redo snapshots; a
  /// redo-side Peel marker holds no image and takes no ordinal
  /// ([exportHistory], [TrackHistory.imageCount]). Each image comes back at
  /// its own length: a length edit's images differ from the live one
  /// (#1168). Read-only — call when not capturing.
  Float32List exportLayer(int channel, int lane, int ordinal);

  /// The heard image (#1713) of the image [exportLayer] reads at the same
  /// [ordinal], as INTERLEAVED STEREO (left, right; two samples per frame),
  /// or an empty list when that image has none. Frame for frame as long as
  /// the clean image. Read-only — call when not capturing.
  Float32List exportLayerHeard(int channel, int lane, int ordinal);

  /// The heard image (#1713) of lane [lane] of track [channel]'s live take,
  /// as [exportTrackLane] reads it but INTERLEAVED STEREO, or an empty list
  /// when the take has none. Read-only — call when not capturing.
  Float32List exportTrackLaneHeard(int channel, int lane);

  /// Lists track [channel]'s history in image-ordinal order with its raw
  /// split ([TrackHistory.undoCount]): split the images by that count, never
  /// by the snapshot's `undoDepth`, which reads 0 while a Clear restore is in
  /// flight. [TrackHistory.none] for an out-of-range [channel]. Read-only.
  TrackHistory exportHistory(int channel);

  /// The content key of each of track [channel]'s images, in the ordinal
  /// order [exportLayer] reads them. A key names one content of the track for
  /// the engine's lifetime: Undo, Redo, Peel, a length edit and a Clear taken
  /// back all keep it, and audio recorded later never has a key seen before.
  /// So a key that is gone names audio the track no longer holds. Read it for
  /// a settled track only; it copies no audio. Empty for an out-of-range
  /// [channel].
  List<int> exportImageKeys(int channel);

  /// Keeps track [channel]'s image at [ordinal] ([exportLayer]) readable while
  /// the player plays on, and returns the hold's id for [readHeldImage].
  ///
  /// It stays the image held whatever Undo, Clear, an overdub or a new take do
  /// to the track. An Undo or Redo step can still be given up when memory runs
  /// short; the loop itself is gone only when a Clear cuts off an overdub over
  /// it. Every hold is given back with [releaseHold]. For a settled track:
  /// throws a [HeldImageGone] when an overdub starts just now, and a
  /// [StateError] when there is no such image.
  int holdImage(int channel, int ordinal);

  /// Reads lane [lane] of the image [hold] keeps, from frame [offset], into
  /// [into]: the clean image (mono), or with [heard] the heard one
  /// (interleaved stereo). Without [into] nothing is copied and the frames
  /// reported are the image's length. `HeldImage` reads one to its end.
  ///
  /// With [recorded] it is read as it was recorded, unconverted, which
  /// [heldRecording] says it can be, and offsets and lengths count recorded
  /// frames.
  HeldRead readHeldImage(
    int hold,
    int lane, {
    bool heard,
    bool recorded,
    int offset,
    Float32List? into,
  });

  /// The rate and the recorded frames of the image [hold] keeps, when it is
  /// still what a session recorded at another rate brought ([beginLayer] with a
  /// [RecordedRate]). Null for any other image: the device's rate says all
  /// about it. Throws a [HeldImageGone] when it is gone.
  ({int frames, int hz})? heldRecording(int hold);

  /// Lets go of [hold].
  void releaseHold(int hold);

  /// Track [channel]'s content revision: it changes on every write to the
  /// track's audio (record, overdub, undo, redo, clear, import), on either
  /// thread, and on nothing else. 0 for an out-of-range [channel]. Cheap and
  /// copy-free, so the session layer can tell an unchanged rig from a changed
  /// one without exporting any audio.
  int trackAudioRev(int channel);

  /// Begins track [channel]'s lane [lane] image at [ordinal], [frames] long, in
  /// an EMPTY track (the ordinal is the pool slot), and takes its memory.
  /// [writeLayer] then gives it its audio block by block. With [heard] it is
  /// the heard image (#1713) of the lane's last image, which must be whole and
  /// as long.
  ///
  /// With [recordedAt] the image was recorded at another rate, and [frames]
  /// counts what was recorded. It stays so and is converted as it plays
  /// (SEG-288). Every lane of an image has the same, lane 0's whole before the
  /// next one's begins. Returns [EngineResult.capacity] when the memory for it
  /// cannot be had.
  ///
  /// Lane 0 comes first. One image of a lane at a time, ordinals contiguous
  /// from 0, each whole before the next; then [finalizeHistory], then
  /// [commitSession]. A clear ends an import that is given up. Returns
  /// [EngineResult.invalid] for a track that is not empty, also until a clear
  /// just posted has run, and for an out-of-range ordinal, and
  /// [EngineResult.notReady] while a heard image of the track is in flight.
  EngineResult beginLayer(
    int channel,
    int lane,
    int ordinal, {
    required int frames,
    RecordedRate? recordedAt,
    bool heard,
  });

  /// The next samples of the image [beginLayer] began: mono, or interleaved
  /// stereo with [heard]. Returns [EngineResult.invalid] for more than it
  /// still waits for, or once the track was cleared.
  EngineResult writeLayer(
    int channel,
    int lane,
    int ordinal,
    Float32List pcm, {
    bool heard,
  });

  /// Gives back the memory of every loop, before a session is opened in its
  /// place. Returns [EngineResult.invalid] while a track holds a take or can
  /// restore one, also until a clear just posted has run, and
  /// [EngineResult.notReady] while the audio thread may still read one: ask
  /// again in a moment.
  EngineResult releaseLoops();

  /// The bytes a session opened now may take: what is free beside the reserve
  /// (SEG-300), and what [releaseLoops] would give back. Null when the free
  /// memory is not known, which means no limit. Gives back what no loop, step
  /// or instrument uses on the way. Control thread.
  ///
  /// With [loops] it is what the loops alone may take, without their steps:
  /// half of the reserve too, so that loops recorded on a device fit there
  /// again when something else takes more memory than it did then.
  int? sessionRoom({bool loops = false});

  /// The bytes an image of [frames] takes on one lane when it is imported
  /// ([beginLayer]), with [heard] those of its heard image.
  int importBytes(int frames, {RecordedRate? recordedAt, bool heard});

  /// Publishes a track reconstructed via [beginLayer] with its [history]
  /// ([exportHistory] order): rebuilds the undo/redo stacks with their kinds
  /// and playhead maps and points playback at the live image (ordinal
  /// [TrackHistory.undoCount]) at its length, every active lane in lockstep.
  /// [imageLengths] gives each image's length in frames by ordinal (#1168);
  /// [TrackHistory.imageCount] images must already be staged at those
  /// lengths on every active lane. Returns [EngineResult.invalid] for a
  /// non-empty track, a history the engine could not hold
  /// ([TrackHistory.malformation]), lengths its lineage does not give
  /// ([TrackHistory.lengthMalformation]), or a torn (missing or short image)
  /// reconstruction.
  EngineResult finalizeHistory(
    int channel,
    TrackHistory history, {
    required List<int> imageLengths,
  });

  /// Gives imported track [channel] the span its take was laid down against
  /// (#1179 Part 4b), as a Session saved it ([TrackSnapshot.spanFrames], or
  /// the master length in force when that was 0): [commitSession] parks it at
  /// its length over that span and keeps the span, so a take recorded after
  /// a retime reads at its own ratio on the recorded clock. Call after the
  /// track's lane-0 import and before the commit; 0 clears it.
  /// [EngineResult.invalid] for a track that is not EMPTY with a take, or a
  /// span past the buffer cap.
  EngineResult importSpan(int channel, int spanFrames);

  /// Gives an imported take the lap it was played on (#854), as a Session
  /// saved it ([TrackSnapshot.anchorLap]). Call after the take's lanes are
  /// imported (a lane-0 import clears it) and before [commitSession], which
  /// reduces it modulo the take's multiple. Invalid for a negative lap or a
  /// track that is not empty with lane 0 imported.
  EngineResult importAnchor(int channel, int anchorLap);

  /// Establishes the master loop at [baseFrames] and leaves every imported
  /// track stopped at its whole-loop multiple (or its length over its
  /// [importSpan]). Restores exactly [loopBeats] beats (denominator notes)
  /// over the loop, `0` for a grid-free loop; a whole-bar loop passes its
  /// bars times the signature's numerator (#1168). Free and Song have no
  /// shared loop (SEG-108): there both are `0`, the master stays dormant and
  /// every imported track is left stopped on its own clock at its own
  /// length. Launch with [AudioEngine.play].
  EngineResult commitSession(int baseFrames, {required int loopBeats});
}

/// Discovery of installed VST3 / CLAP plugins (umbrella D-SCAN).
///
/// The whole surface runs on the control thread and an engine-owned dedicated
/// scan thread — never the audio callback — so a scan is safe while the engine
/// is running. A scan is asynchronous: [scanBegin] launches it, the caller
/// polls [scanPoll] for progress and reads finished entries with [scanResults],
/// and [scanCancel] stops it. Loading a plugin into the FX graph is a later
/// slice.
abstract interface class EnginePluginHosting {
  /// Starts an asynchronous scan of the installed plugins. Returns
  /// [EngineResult.ok] once the scan thread is launched,
  /// [EngineResult.alreadyRunning] if a scan is already in progress. Pass
  /// [rescan] to hint that any native cache should be ignored.
  EngineResult scanBegin({bool rescan = false});

  /// Reads the current scan progress. Safe to call repeatedly on a timer.
  PluginScanProgress scanPoll();

  /// Reads every descriptor discovered so far (growing while the scan runs,
  /// complete once [PluginScanProgress.done]). Includes failed entries
  /// ([PluginDescriptor.isAvailable] is `false` for those).
  List<PluginDescriptor> scanResults();

  /// Cancels an in-progress scan and joins the scan thread. Idempotent and safe
  /// to call when no scan is running.
  EngineResult scanCancel();

  /// Loads the scanned plugin [pluginId] into lane FX chain slot [index] of
  /// (channel, lane), at the plugin's default state (umbrella D-LIFE). The load
  /// + activate happen on the control thread; the audio thread renders dry
  /// passthrough until the slot is published. Returns a [PluginSlotHandle] on
  /// success, or `null` on failure (unknown id / load error / unsupported
  /// build). Activate the entry in the chain with the matching
  /// `setLaneFxCount`, as for a built-in effect.
  PluginSlotHandle? setLanePlugin({
    required int channel,
    required int lane,
    required int index,
    required String pluginId,
  });

  /// Like [setLanePlugin] but for monitor input [input]'s chain slot [index].
  PluginSlotHandle? setMonitorPlugin({
    required int input,
    required int index,
    required String pluginId,
  });

  /// Clears the plugin in lane FX slot [index] of (channel, lane): the audio
  /// thread stops forwarding to it, then the host is destroyed after a
  /// quiescent handshake (no audio-thread free). The entry returns to empty.
  EngineResult clearLanePlugin({
    required int channel,
    required int lane,
    required int index,
  });

  /// Like [clearLanePlugin] but for monitor input [input]'s chain slot [index].
  EngineResult clearMonitorPlugin({required int input, required int index});

  /// The metadata for every parameter the plugin in [slot] exposes, in index
  /// order (umbrella D-PARAM). Empty if [slot] is not a live plugin slot.
  List<PluginParamInfo> pluginParamInfos(PluginSlotHandle slot);

  /// The current plain value of parameter [paramId] of the plugin in [slot].
  double pluginParamGet(PluginSlotHandle slot, int paramId);

  /// The plugin's own display string for parameter [paramId] at the plain
  /// [value] (e.g. `-6.0 dB`, `Lowpass`), or null when the plugin offers no
  /// text for it. Lets the UI label discrete params and read out continuous
  /// ones in their real units.
  String? pluginParamValueText(
    PluginSlotHandle slot,
    int paramId,
    double value,
  );

  /// Queues parameter [paramId] of the plugin in [slot] to the plain [value].
  /// Thread-safe: enqueued and applied via the SDK's event mechanism on the
  /// next process block — never a direct audio-thread store. Returns
  /// [EngineResult.ok] or [EngineResult.invalid].
  EngineResult pluginParamSet(PluginSlotHandle slot, int paramId, double value);

  /// Opens the plugin in [slot]'s own native editor in a host-owned top-level
  /// window (umbrella D-WIN; macOS + Windows — Linux/X11 is not yet
  /// implemented). Idempotent. Returns [EngineResult.ok],
  /// [EngineResult.invalid] for a non-live slot, or [EngineResult.unsupported]
  /// when there is no editor / the platform is not supported.
  EngineResult pluginEditorOpen(PluginSlotHandle slot);

  /// Force-closes the plugin in [slot]'s editor window (D-WIN teardown).
  /// Idempotent. Returns [EngineResult.ok] or [EngineResult.invalid].
  EngineResult pluginEditorClose(PluginSlotHandle slot);

  /// Whether the plugin in [slot]'s editor window is currently open.
  bool pluginEditorIsOpen(PluginSlotHandle slot);

  /// Captures the plugin in [slot]'s opaque state for session persistence
  /// (umbrella D-P1). Empty when the plugin exposes no state or capture failed
  /// — the dry-recording invariant never depends on success.
  Uint8List pluginStateGet(PluginSlotHandle slot);

  /// Restores the plugin in [slot] from a blob captured by [pluginStateGet].
  /// Returns [EngineResult.ok], [EngineResult.invalid] for a non-live slot, or
  /// [EngineResult.unsupported] when the plugin rejects it.
  EngineResult pluginStateSet(PluginSlotHandle slot, Uint8List state);
}

/// Performance-recording capture (parts 1-2 of the DAW-export stack): arming
/// and disarming the RT-safe audio-thread taps that copy the master capture
/// (before the master gain and limiter), each actively-monitored input as
/// heard, and every input and instrument raw (#1805) into lock-free capture
/// rings, and the background drain thread that writes each stream as ordered
/// 32-bit float WAV parts (`master-001.wav`, …, `input-<n>-001.wav`,
/// `input-raw-<n>-001.wav`) plus a `performance.json` sidecar (#1198).
///
/// Status is read back via [EngineSnapshot] ([EngineSnapshot.isPerfArmed] /
/// [EngineSnapshot.perfFrames] / [EngineSnapshot.perfOverruns]), the same way
/// every other engine status surfaces. A part's header carries zero sizes
/// until it is sealed, so whatever a crash leaves is still whole frames after
/// a fixed 84-byte header.
abstract interface class EnginePerformanceCapture {
  /// Arms performance-recording capture: allocates the master + per-monitor
  /// rings, freezes the set of captured inputs to whichever are currently
  /// monitored, publishes them to the audio thread, and starts the drain
  /// thread writing [target] (its capture directory is created if missing).
  /// Idempotent — calling this while already armed is a no-op success (the
  /// armed take keeps its original target). Returns [EngineResult.notRunning]
  /// if the engine is not configured, [EngineResult.invalid] when the capture
  /// directory is empty, the part size has no room for a frame or exceeds the
  /// RIFF limit, the ring seconds are negative, nothing is enabled to capture
  /// (every output disabled), or the rings could not be allocated, or
  /// [EngineResult.device] if the drain thread could not be started (e.g. a
  /// directory could not be created) or a previous disarm's quiescent wait
  /// bailed out and left a stale drain session live. Returns
  /// [EngineResult.notReady] while the take before it is still being saved
  /// ([EngineSnapshot.isPerfSaving]).
  EngineResult perfArm(PerfTarget target);

  /// Sets the capture policy the NEXT [perfArm] freezes for its take (slice
  /// 3b). `false` (the initial value) taps the captured destination after
  /// its chain and before its level, Mono/balance, mute, the master gain and
  /// the limiter, so adjusting the PA during a performance does not reach the
  /// take; `true` also applies the selected destination level and mute.
  /// A running take keeps its armed policy. The frozen policy of the armed
  /// take, or the pending one while disarmed, is in
  /// [EngineSnapshot.perfFollowOutput]. Unlike the mix settings this is a
  /// PREFERENCE and survives a device change: it is not re-applied on a
  /// (re)start because a (re)start does not clear it.
  EngineResult setPerfFollowOutput({required bool follow});

  /// Says that the bundle has track [channel]'s loop as it was at the content
  /// revision [rev] ([SessionIo.trackAudioRev], read before the loop was).
  /// Said right before [perfArm] or [perfDisarm] for each loop written with
  /// its snapshot: any other loop, and one that changed since, has its image
  /// staged by the capture itself.
  void perfNoteLoop(int channel, int rev);

  /// Disarms performance-recording capture: signals the audio thread to stop
  /// writing, waits for a quiescent handshake to confirm it has (never a
  /// use-after-free / audio-thread free), and returns once the take's audio is
  /// complete. The loop images that are not written yet follow: the take may
  /// be read, and another one armed, once [EngineSnapshot.isPerfSaving] is
  /// false. Idempotent — calling this while already disarmed is a no-op
  /// success. Returns [EngineResult.device] if the callback could not be
  /// confirmed quiescent (a stalled device); the rings and drain thread are
  /// left retracted-but-running and are reclaimed by a later retry or when
  /// the engine is disposed.
  EngineResult perfDisarm();

  /// Total and free bytes of the volume holding [path], or `null` if the
  /// platform could not answer (a path that does not exist, a filesystem that
  /// cannot report).
  ///
  /// This is a question about a directory, not about a running capture, so it
  /// is also the check made before arming one, and the figure the Storage page
  /// draws for Internal and for each removable volume (#1177). It lives on the
  /// engine because Dart has no free-space API, and the `df` subprocess that
  /// filled that gap turned out to be the single most expensive thing on the
  /// appliance's real-time path: `Process.run` is fork() + exec(), fork() holds
  /// the process's mmap_lock for write for milliseconds while it copies a
  /// 1.7 GB address space's page tables, and under PREEMPT_RT the audio
  /// thread's next page fault sleeps behind it. Every audible dropout measured
  /// on the Pi 5 bench landed within 3 ms of one (#806).
  VolumeSpace? volumeSpace(String path);

  /// Starts an offline render of the finalized capture at [captureDir]: a
  /// worker thread reconstructs every lane of each non-empty track as a
  /// full-length dry and wet stem by replaying `events.log` against the
  /// capture's snapshots and retired-layer files, and writes
  /// `stems/dry/track<channel>-lane<lane>.wav`,
  /// `stems/wet/track<channel>-lane<lane>.wav`, for a track with effects of
  /// its own the track as it was heard, `stems/heard/track<channel>.wav`
  /// (SEG-362), their index `stems/stems.json` and the master
  /// `stems/wet/master.wav`, which a take armed before capture destinations
  /// does not get (#1855;
  /// docs/formats/performance-manifest-format.md, #1824). A track's status
  /// below succeeds when all its stems do. Reads only from disk — no
  /// live-engine dependency, so a render runs correctly whether or not this
  /// engine is currently armed or looping. Returns [EngineResult.ok] once the
  /// worker thread is launched (this call never blocks on the render itself),
  /// [EngineResult.invalid] for an empty [captureDir], or
  /// [EngineResult.alreadyRunning] if a render is already active.
  EngineResult renderBegin(String captureDir);

  /// Reads the current render's progress. Safe to call repeatedly (e.g. on a
  /// timer) whether or not a render is active — [PerformanceRenderProgress.
  /// empty] when none is.
  PerformanceRenderProgress renderPoll();

  /// Reads every track's render outcome discovered so far (every track's
  /// once the stems are written, which the tracks finish together, just
  /// before [PerformanceRenderProgress.done]). A per-track failure
  /// ([PerformanceRenderTrackStatus.succeeded] `false`) does not abort the
  /// render — the umbrella's partial-success posture.
  List<PerformanceRenderTrackStatus> renderTrackStatuses();

  /// Cancels an in-progress render and joins the worker thread; a no-op when
  /// no render is active. Cancellation is checked once per block of the
  /// render (#1747), so this returns once the worker has stopped, a block
  /// later at most, and removes the stems it had begun: no partial stem file
  /// stays.
  EngineResult renderCancel();

  /// Starts writing the listening copy of a finished take (SEG-350): its main
  /// recording at the loudness of released music, with its peaks held.
  ///
  /// [files] are the names of the main recording's parts in [captureDir], in
  /// order. Each gets a 24-bit WAV of the same name and length in the
  /// `listening` folder, which appears when all of them are whole and on the
  /// disk; an older one must be gone. The work reads only those files, on a
  /// thread of its own, so playing goes on beside it.
  ///
  /// Returns [EngineResult.alreadyRunning] until the last work has stopped.
  EngineResult listeningCopyBegin(String captureDir, List<String> files);

  /// How the last listening copy ended, or null while it is written.
  ///
  /// [EngineResult.ok] when it is in place or none was begun,
  /// [EngineResult.notReady] when it was cancelled, anything else when it
  /// failed. Nothing is left behind unless it is in place.
  EngineResult? listeningCopyResult();

  /// Asks the work on a listening copy to stop, without waiting for it.
  void listeningCopyCancel();

  /// Starts rendering one looper track of the finished take in [captureDir]
  /// again, as it was heard but through the pedals of [spec] (SEG-349), into
  /// the file [out].
  ///
  /// [spec] is the JSON that `le_perf_remake_begin` describes. The file is a
  /// stereo float WAV as long as the take. Until it is whole it is
  /// `[out].part`, where the frames that [remakeFrames] tells can be read. The
  /// work reads only the files of the take, on a thread of its own, so playing
  /// goes on beside it.
  ///
  /// Returns [EngineResult.alreadyRunning] until the last work has stopped.
  EngineResult remakeBegin(
    String captureDir, {
    required String spec,
    required String out,
  });

  /// How many frames of the last remake can be read.
  int remakeFrames();

  /// How the last remake ended, or null while it runs.
  ///
  /// [EngineResult.ok] when the file is in place or none was begun,
  /// [EngineResult.notReady] when it was cancelled, [EngineResult.invalid] when
  /// the take or the spec could not be read, [EngineResult.device] when memory
  /// or the disk ran short. Nothing is left behind unless it is in place.
  EngineResult? remakeResult();

  /// Asks a remake to stop, without waiting for it.
  void remakeCancel();
}

/// The backing player's voice (#1200): one engine-owned stereo file played
/// from RAM, routed like the click (before the output buses), never part of
/// stems or loop takes. Files come from an `AudioDecoder`; a successful
/// [backingLoad] or [backingStageNext] transfers the samples to the engine
/// (`DecodedAudio.ownership` reads `transferred`), any refusal leaves them
/// the caller's. See `segno_engine_api.h` for the native contract.
abstract interface class BackingControl {
  /// Replaces the loaded file at the next block, fading out a sounding one.
  /// [item] is the caller's token, reported back in [backingState]; [play]
  /// starts it at frame 0. [EngineResult.invalid] for audio that is not the
  /// caller's, decoded for another rate, or a full command ring;
  /// [EngineResult.notReady] while a replaced buffer is still on its way back
  /// (retry after one block); [EngineResult.capacity] past the backing
  /// memory budget; [EngineResult.notRunning] when not configured.
  EngineResult backingLoad(
    DecodedAudio audio, {
    required int item,
    required bool play,
  });

  /// Stages the file End = Next continues into; null clears the stage. Same
  /// ownership and refusals as [backingLoad].
  EngineResult backingStageNext(DecodedAudio? audio, {required int item});

  /// Unloads the loaded and staged files (fading out a sounding one).
  EngineResult backingClear();

  /// Play, pause or stop the loaded file; nothing loaded is a no-op.
  EngineResult backingTransport(BackingTransportOp op);

  /// Moves the loaded file to [frame], clamped; playing or paused is kept.
  EngineResult backingSeek(int frame);

  /// The End setting (persists across configure).
  EngineResult setBackingEnd(BackingEnd mode);

  /// The backing output channel mask (persists across configure).
  EngineResult setBackingOutput(int mask);

  /// The backing gain, clamped to 0..2 (persists across configure).
  EngineResult setBackingLevel(double gain);

  /// The backing balance, clamped to -1..1 (persists across configure).
  EngineResult setBackingPan(double pan);

  /// The click pan, clamped to -1..1 (persists across configure).
  EngineResult setClickPan(double pan);

  /// The voice as of the last processed block; also frees the buffers the
  /// audio thread has finished with.
  BackingState backingState();
}

/// The Library's audition voice (#1178): one preview, isolated from the rig.
///
/// It plays an audio file once into one output pair, summed after the output
/// buses and before the master bus, so no destination's chain, level or mute
/// touches it, no performance capture, stem or loop take contains it, and
/// only the master gain and the limiter shape it. The file is decoded by the
/// engine's one decoder (WAV and MP3, converted to the engine's rate; FLAC
/// is compiled out until the vendored miniaudio carries the fix for
/// CVE-2024-41147, and reads as [EngineResult.invalid]), at
/// most [kAuditionMaxSeconds] of it, off the calling isolate.
abstract interface class EngineAudition {
  /// Decodes the audio file at [path] off the calling isolate and starts it
  /// on every enabled output pair at the next block (#1305), replacing a
  /// preview already playing. A channel the output gate disables stays
  /// silent; with no output enabled the start is refused with
  /// [EngineResult.invalid] before anything decodes. Retries
  /// once, a block later, when the voice is still handing back the preview
  /// before last ([EngineResult.notReady]).
  ///
  /// [stillWanted] is asked once the decode is done and before each start:
  /// when it answers false the decoded preview is dropped, nothing reaches
  /// the voice, and the answer is [AuditionStart.cancelled]. A caller whose
  /// request was superseded while the file decoded so never replaces the
  /// preview that superseded it.
  Future<AuditionStart> auditionStartFile(
    String path, {
    bool Function()? stillWanted,
  });

  /// Silences the preview at the next block; a no-op when none plays.
  EngineResult auditionStop();

  /// The voice as of the last processed block. Also the point where the
  /// engine frees the previews the audio thread has finished with.
  AuditionState auditionState();

  /// [buckets] absolute peaks (the louder side of each bucket) over the whole
  /// audio file at [path], streamed through the same decoder off the calling
  /// isolate with no PCM kept (`le_backing_probe_file`); null when the file
  /// does not decode. For the Library's preview lanes.
  Future<Float32List?> filePeaks(String path, {required int buckets});
}

/// The shared render recipe (#1202) behind Bounce and Save selected audio:
/// the selected recorded tracks rendered offline over their common cycle or a
/// chosen bar length, regardless of transport, Mute and Solo, with their
/// levels, Pre (as printed) and Post processing, optionally the All tracks
/// chain, and never live inputs, click, outputs or the master. One job at a
/// time; [pollRender] is also the job's staging heartbeat, so a caller polls
/// it until the job ends.
abstract interface class EngineSelectedRender {
  /// The verdict and plan for [request], with no job: [EngineResult.ok] with
  /// the plan, or [EngineResult.noCommonCycle], [EngineResult.capacity],
  /// [EngineResult.invalid], [EngineResult.notReady] or
  /// [EngineResult.notRunning] with none.
  RenderMeasurement measureRender(RenderRequest request);

  /// Starts a job: any [measureRender] refusal, [EngineResult.alreadyRunning]
  /// while a job runs, [EngineResult.capacity] when its bytes do not fit,
  /// [EngineResult.unsupported] without a render worker, or [EngineResult.ok]
  /// with the job id.
  RenderAdmission beginRender(RenderRequest request);

  /// The job's status, or `null` for a job the engine no longer holds
  /// (cancelled, or replaced by a newer job).
  RenderJobStatus? pollRender(int job);

  /// A finished memory job's interleaved stereo result (at most [maxFrames]
  /// frames), or `null` when the job is unknown, not finished or not a memory
  /// job.
  Float32List? copyRender(int job, {required int maxFrames});

  /// Cancels and releases [job]. A file job leaves no partial file.
  EngineResult cancelRender(int job);

  /// Puts a finished memory render on one track. Admission is
  /// [EngineResult.ok] with the request to read back, or a refusal that
  /// changed nothing: [EngineResult.notReady] (a track is busy),
  /// [EngineResult.tracksChanged] (a source changed since the render),
  /// [EngineResult.modeMismatch], [EngineResult.capacity] or
  /// [EngineResult.invalid]. A callback refusal changes nothing either.
  RequestAdmission bounce(BounceRequest request);

  /// Puts a decoded file on an empty track, stopped (SEG-225). Undo and Redo
  /// are [recoverBounce]'s. Refusals, which change nothing:
  /// [EngineResult.notReady] (the track is not empty, or another one records
  /// or waits to record the take that defines the loop),
  /// [EngineResult.tooLong] (the file is longer than its length),
  /// [EngineResult.modeMismatch] (the length does not fit the loop),
  /// [EngineResult.tracksChanged] (bars beside another take),
  /// [EngineResult.externalClock] (bars under an external clock that is not
  /// synced, or that runs at another tempo than they give),
  /// [EngineResult.capacity] or [EngineResult.invalid] (another sample rate,
  /// or bars at a tempo outside 30 to 300 BPM).
  RequestAdmission importAudio(ImportRequest request);

  /// Undoes or redoes a whole Bounce, its cleared sources included.
  /// [EngineResult.invalid] when no Bounce is the next step on its
  /// destination, [EngineResult.tracksChanged] when a newer edit on one of
  /// its tracks comes first; the other refusals are [bounce]'s.
  RequestAdmission recoverBounce(BounceRecovery request);

  /// The Bounce that owns [channel]'s next Undo step (or Redo step, with
  /// [redo]), or `null` when that step is an ordinary one.
  BounceGroup? bounceGroup({required int channel, required bool redo});

  /// Asks the Bounce, or the Undo or Redo of one, still on its way to track
  /// [channel] to end without changing any track. Its receipt then reads
  /// [EngineResult.tracksChanged], or `ok` when it had already gone in.
  /// [EngineResult.invalid] when none is on its way.
  EngineResult withdrawBounce({required int channel});
}

/// Instrument slots (#1197): up to [kMaxInstruments] synthesized mono
/// sources, slot `k` being source `kInstrumentSourceBase + k` wherever a
/// source is named. Notes and patch changes reach the audio thread in the
/// order they were posted, and a release can never be crowded out by notes.
/// Control-thread calls, like every other command.
abstract interface class InstrumentHost {
  /// The engine's synthesis catalogue: every patch and every family's
  /// parameters. A pure read; the same for the life of the build.
  SynthCatalogue synthCatalogue();

  /// Gives instrument [slot] patch [patch] (an index into [synthCatalogue],
  /// or `null` for none) with [params] (three 0..100 settings, or `null` for
  /// the patch's defaults). A changed patch fades the slot's voices out.
  /// Returns [EngineResult.unknownPatch] for an index the build does not
  /// define, [EngineResult.capacity] when the event ring is full (nothing
  /// changed: retry), [EngineResult.notRunning] before the engine is
  /// configured.
  EngineResult setInstrument({
    required int slot,
    required int? patch,
    List<double>? params,
  });

  /// Sets family parameter [param] (`0..2`) of [slot] to [value] (0..100,
  /// clamped), applied from the next block. [EngineResult.noInstrument] when
  /// the slot has no patch.
  EngineResult setInstrumentParam({
    required int slot,
    required int param,
    required double value,
  });

  /// The value each parameter of [device] starts at, in the device's native
  /// parameter order and units ([InstrumentDevice.params] of them). A pure
  /// read; the same for the life of the build.
  List<double> instrumentDeviceDefaults(InstrumentDevice device);

  /// Gives instrument [slot] [device] with [values] (exactly
  /// [InstrumentDevice.params] of them, in the device's native parameter
  /// order and the units its presets store; each clamped to its range), in
  /// place of a patch or another device, whose voices fade out. Returns
  /// [EngineResult.invalid] for a wrong count or a NaN value,
  /// [EngineResult.capacity] when the event ring is full (nothing changed:
  /// retry), [EngineResult.notRunning] before the engine is configured.
  EngineResult setInstrumentDevice({
    required int slot,
    required InstrumentDevice device,
    required List<double> values,
  });

  /// Sets parameter [param] (an index in the device's native order) of the
  /// device [slot] plays to [value] (clamped to its range), applied from the
  /// next block. [EngineResult.noInstrument] when the slot plays no device,
  /// [EngineResult.invalid] for a parameter the device does not have or a
  /// NaN value.
  EngineResult setInstrumentDeviceParam({
    required int slot,
    required int param,
    required double value,
  });

  /// Sets every parameter of the device [slot] plays to [values] (as many as
  /// the device has, in its native order, each clamped to its range), applied
  /// together from the next block while its voices sound on. Several
  /// parameters at once go through this: an Operator wave is built once.
  /// [EngineResult.noInstrument] when the slot plays no device,
  /// [EngineResult.invalid] for another number of values or a NaN.
  EngineResult setInstrumentDeviceParams({
    required int slot,
    required InstrumentDevice device,
    required List<double> values,
  });

  /// The value each parameter of [effect] starts at, in its native parameter
  /// order and units ([InstrumentEffect.params] of them). A pure read.
  List<double> instrumentEffectDefaults(InstrumentEffect effect);

  /// Plays instrument [slot] through [effects], in that order, from the next
  /// block; none takes its effects away. Whatever the slot plays goes through
  /// them, and they fade in over 5 ms from the effects before. The first
  /// value of every effect is On. An effect's sound is copied, and takes the
  /// shape the values give it now.
  /// [EngineResult.invalid] for more than [kInstrumentEffectsMax] effects, a
  /// wrong count of values, a NaN or a sound the effect cannot take (nothing
  /// changed);
  /// [EngineResult.capacity] when memory runs out (the slot then has none);
  /// [EngineResult.notRunning] before the engine is configured.
  EngineResult setInstrumentEffects({
    required int slot,
    required List<InstrumentEffectValues> effects,
  });

  /// Whether memory has room for [bytes] more of the instruments' sounds, with
  /// the old Undo steps that go when a sound takes their place. None goes for
  /// the question.
  bool instrumentSoundFits(int bytes);

  /// The bytes that a slot takes to play [effects].
  int instrumentEffectsBytes(List<InstrumentEffectValues> effects);

  /// The bytes that a slot takes to play a rack of [chains], with all that is
  /// in them.
  int instrumentRackBytes(List<InstrumentRackChain> chains);

  /// Sets every parameter of effect [index] of those [slot] was last given,
  /// which is [values]' effect, from the next block.
  /// [EngineResult.invalid] for an effect the slot does not have there, a
  /// wrong count of values or a NaN.
  EngineResult setInstrumentEffectParams({
    required int slot,
    required int index,
    required InstrumentEffectValues values,
  });

  /// Hands Wavetable oscillator [oscillator] (0 or 1) of [slot] its
  /// wavetable: [samples] holds whole frames of [kWavetableFrame] samples,
  /// at most [kWavetableFramesMax] of them; none goes back to the built-in
  /// table. The slot keeps it until another is handed over, whatever device
  /// it plays meanwhile. Built on the calling thread. [EngineResult.invalid]
  /// for another oscillator or slot, or samples that are not whole frames.
  EngineResult setInstrumentWavetable({
    required int slot,
    required int oscillator,
    required Float32List samples,
  });

  /// Hands the sample player of [slot] its zones, at most
  /// [kSamplerZonesMax]: a note plays every zone whose key and velocity
  /// ranges hold it. The samples are copied on the calling thread and taken
  /// at the next block, the voices of the zones they replace fading; none
  /// means silence. The slot keeps them until others are handed over,
  /// whatever device it plays meanwhile. [EngineResult.invalid] for another
  /// slot, too many zones or a zone that is not valid
  /// ([InstrumentSampleZone.isValid]); [EngineResult.capacity] when memory
  /// runs out.
  EngineResult setInstrumentSamples({
    required int slot,
    required List<InstrumentSampleZone> zones,
  });

  /// Hands [device] of [slot], [InstrumentDevice.impulse] or
  /// [InstrumentDevice.drumSampler], its pads' samples, at most one a pad (a
  /// pad given two plays the last; a pad given none is silent; the Drum Sampler
  /// plays pad 0 alone). The samples are copied on the calling thread and taken
  /// at the next note or block. The slot keeps them until others are handed
  /// over, whatever device it plays meanwhile. [EngineResult.invalid] for
  /// another slot or device, a sample that is not valid ([PadSample.isValid])
  /// or more than [kPadsMax] samples; [EngineResult.capacity] when memory runs
  /// out.
  EngineResult setPadSamples({
    required int slot,
    required InstrumentDevice device,
    required List<PadSample> samples,
  });

  /// Hands [slot] the [chains] its rack plays, at most [kRackChainsMax]: a
  /// slot whose device is [InstrumentDevice.rack] plays them from the next
  /// block, those before fading out; none plays nothing. Everything in them
  /// is copied on the calling thread. The slot keeps them until others are
  /// handed over, whatever device it plays meanwhile.
  /// [EngineResult.invalid] for another slot or a chain the engine does not
  /// take ([InstrumentRackChain.isValid]; one in a rack that is not before
  /// it), [EngineResult.capacity] when memory runs out (nothing changed),
  /// [EngineResult.notRunning] before the engine is configured.
  EngineResult setInstrumentRack({
    required int slot,
    required List<InstrumentRackChain> chains,
  });

  /// Gives the notes of all instruments together, with the instruments' own
  /// effects, [nsPerFrame] nanoseconds a frame: the engine keeps as many notes
  /// as fit, and the oldest fade for a new one. 0, the default after every
  /// configure, sets no limit. [EngineResult.invalid] below 0.
  EngineResult setNotesRoom(int nsPerFrame);

  /// Fades every voice of [slot] out: its definition was removed.
  EngineResult resetInstrument(int slot);

  /// Starts [note] (`0..127`) at [velocity] (`1..127`) on [slot] for
  /// [origin], the caller's identity for the note: [instrumentRelease] with
  /// the same origin ends it. One origin, one sounding note: a note-on for
  /// an origin still held on [slot] replaces that voice (a voice held on
  /// only by sustain rings on); a chord uses [instrumentChordOn].
  /// [EngineResult.noInstrument] for an empty slot; [EngineResult.capacity]
  /// when the event ring is full (the note is not played and is counted in
  /// `InstrumentsSnapshot.eventsRefused`). Control-thread origins never
  /// collide with MIDI notes.
  EngineResult instrumentNoteOn({
    required int slot,
    required int origin,
    required int note,
    required int velocity,
  });

  /// Starts [notes] (1..`kMaxChordNotes`, each `0..127`) together on [slot]
  /// for one [origin]: a chord with one identity, ended together by
  /// [instrumentRelease]. All or nothing: [EngineResult.capacity] when the
  /// ring cannot take every note (nothing plays).
  EngineResult instrumentChordOn({
    required int slot,
    required int origin,
    required List<int> notes,
    required int velocity,
  });

  /// Releases every voice started for [origin], on every instrument.
  /// [EngineResult.capacity] only when the release lane is full: the caller
  /// must retry, never drop a release.
  EngineResult instrumentRelease(int origin);

  /// Adds ([on]) or removes a sustain contributor [origin] on [slot] (a pedal
  /// or switch holding sustain). Released notes ring until every contributor,
  /// these and each MIDI port's CC64, lets go. Removing has the same
  /// never-drop rule as [instrumentRelease].
  EngineResult instrumentSustain({
    required int slot,
    required int origin,
    required bool on,
  });

  /// Publishes which MIDI every slot plays: [routes] has one entry per slot
  /// (missing entries play no MIDI). The engine switches tables at a block
  /// boundary; a second publish before the first was picked up returns
  /// [EngineResult.notReady] (retry on the next snapshot, latest wins).
  /// [EngineResult.invalid] when a field is out of range or there are more
  /// than [kMaxInstruments] entries.
  EngineResult setInstrumentRoutes(List<InstrumentRoute> routes);
}

/// The engine's MIDI input ports, shared by instrument routing and clock
/// sync (#1197, #1228): an open capture attached to a port is read by the
/// audio thread directly, without passing through Dart.
abstract interface class MidiInputSink {
  /// Attaches [capture] to engine MIDI input [port]
  /// (`0..kMaxMidiPorts-1`). A capture attached elsewhere moves; whatever was
  /// on [port] is detached first, and its notes end.
  EngineResult attachMidiInput(MidiCaptureHandle capture, {required int port});

  /// Detaches whatever capture is on [port]; its notes end. [EngineResult.ok]
  /// also when nothing was attached.
  EngineResult detachMidiInput(int port);
}

/// MIDI clock (#1228): which input port sets the tempo, and what each MIDI
/// output is sent. The source's capture is attached through [MidiInputSink].
///
/// The engine keeps every setting here, and every attached output, through a
/// stop, a start and a reopen; a new engine has none of them.
abstract interface class ClockSync {
  /// Asks for the clock vector [settings]. An admitted request's outcome is
  /// published under its number ([ClockSyncSnapshot.receipt]).
  /// [EngineResult.syncLocked] when it changes the source while a track
  /// records, overdubs or is armed, or a count-in runs.
  RequestAdmission setClockSync(ClockSyncVector settings);

  /// Gives the open output [output] to the engine as output [slot]
  /// (`0..kMaxMidiOutputs-1`). [EngineResult.device] when it is not open.
  /// Closing the output takes it off again.
  EngineResult attachMidiOutput(MidiOutputHandle output, {required int slot});

  /// Takes the output off [slot], sending it the Stop it is owed.
  /// [EngineResult.ok] also when nothing was attached.
  EngineResult detachMidiOutput(int slot);

  /// What output [slot] is sent. It can be set before an output is attached,
  /// and outlives it. [EngineResult.invalid] for an offset outside
  /// ±[kMaxClockOffsetMs].
  EngineResult setClockOutput(int slot, ClockOutputConfig config);
}

/// The interface's own input switches (#1646): Inst or Line, Pad, Air and
/// 48 V phantom power, read from and written to the card the engine records
/// from. No engine handle is needed, and nothing is stored: the interface
/// keeps its own settings. Both calls reach the USB device, so the native
/// engine runs them off the calling isolate.
abstract interface class InterfaceInputControl {
  /// Reads the switches of the card behind capture device [captureDeviceId]
  /// (empty: the system default, which has none).
  Future<InterfaceInputsInfo> readInterfaceInputs(String captureDeviceId);

  /// Sets [control] of input or 48 V switch [index] (0-based) to [value] on
  /// the card behind [captureDeviceId], and reads it back.
  /// [EngineResult.invalid] when the card has no such switch,
  /// [EngineResult.device] when it refuses the value or does not keep it,
  /// [EngineResult.unsupported] off Linux.
  Future<EngineResult> setInterfaceInput(
    String captureDeviceId, {
    required InterfaceControl control,
    required int index,
    required int value,
  });
}

/// The data-layer boundary over the native audio engine, composed from the
/// role interfaces above (interface-segregation: a consumer can depend on the
/// slice it needs — [SessionIo], [EngineMetering], … — instead of the whole
/// surface).
///
/// Repositories depend on this interface (or a role slice) and inject a fake in
/// tests; the production implementation is `NativeAudioEngine`, which drives
/// the native engine over FFI.
abstract interface class AudioEngine
    implements
        EngineAudition,
        EngineLifecycle,
        EngineMetering,
        LooperTransport,
        EngineRouting,
        TempoControl,
        LooperModeControl,
        MasterBusControl,
        EffectsControl,
        MonitorControl,
        InstrumentHost,
        MidiInputSink,
        ClockSync,
        EnginePluginHosting,
        EnginePerformanceCapture,
        EngineSelectedRender,
        SessionIo,
        BackingControl,
        InterfaceInputControl;
