// The `Array<Uint64>` index operator the fixed-width telemetry arrays
// (`le_cb_window_snapshot.buckets` / `.xruns`, both declared
// `ffi.Array<ffi.Uint64>` in the generated bindings) are read through is a
// dart:ffi extension, so the library has to be imported for it to be in scope.
import 'dart:ffi';

import 'package:meta/meta.dart';
import 'package:segno_engine/src/clock_sync.dart';
import 'package:segno_engine/src/fx_draining.dart';
import 'package:segno_engine/src/fx_recipe.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';
import 'package:segno_engine/src/instruments.dart';

/// The maximum number of lanes a single track can hold, mirroring the native
/// `LE_MAX_LANES`. Referenced (not re-typed) so it can never drift from the C.
const int kMaxLanes = LE_MAX_LANES;

/// The number of hardware channels the engine can open per direction,
/// mirroring the native `LE_MAX_CHANNELS`. Referenced (not re-typed) so it
/// can never drift from the C. Bounds the hardware channel index the engine
/// accepts (trim, pairing) and caps the per-channel meter lists on
/// [EngineSnapshot], which are sized to the open device, not to this.
const int kMaxChannels = LE_MAX_CHANNELS;

/// The number of looper tracks, mirroring the native `LE_MAX_TRACKS`.
/// Referenced (not re-typed) so it can never drift from the C.
const int kMaxTracks = LE_MAX_TRACKS;

/// The number of sources the live-monitor path covers, mirroring the native
/// `LE_MAX_MONITORED_INPUTS`. Referenced (not re-typed) so it can never drift
/// from the C.
///
/// Every input the engine can open can be monitored (accepted design, slice
/// 3), and so can every instrument source (#1197: [kMaxChannels] + slot), so
/// this is [kMaxChannels] plus the instrument slots. It stays a distinct name
/// from [kMaxLanes], which bounds a different thing (lanes per track). The old
/// name for this (`kMaxInputs`) was misread at least once (#558) as a cap on
/// what a socket could be NAMED.
const int kMaxMonitoredInputs = LE_MAX_MONITORED_INPUTS;

/// The number of output buses the engine can address (one per stereo pair
/// of [kMaxChannels] outputs), mirroring the native `LE_MAX_OUTPUT_BUSES`.
const int kMaxOutputBuses = LE_MAX_OUTPUT_BUSES;

/// Phase of the loopback round-trip latency harness.
///
/// Mirrors the native `le_latency_state` enum.
enum LatencyState {
  /// No measurement has been requested.
  idle,

  /// An impulse has been emitted and the engine is waiting for it to return.
  measuring,

  /// A measurement completed; [EngineSnapshot.measuredLatencyMs] is valid.
  done,

  /// No loopback signal was detected within the measurement window.
  timeout,

  /// The measurement was cancelled (`AudioEngine.cancelLatency`, a device
  /// loss, or a take running when it was asked); the record offset is
  /// unchanged.
  cancelled;

  /// Maps a native `le_latency_state` integer to a [LatencyState].
  static LatencyState fromCode(int code) => switch (code) {
    0 => LatencyState.idle,
    1 => LatencyState.measuring,
    2 => LatencyState.done,
    3 => LatencyState.timeout,
    4 => LatencyState.cancelled,
    _ => LatencyState.idle,
  };
}

/// The per-track looper state machine.
///
/// Mirrors the native `le_track_state` enum.
enum TrackState {
  /// No audio captured yet.
  empty,

  /// Capturing the first pass (or overwriting one loop on a new track).
  recording,

  /// Summing input into the existing loop.
  overdubbing,

  /// Looping playback.
  playing,

  /// Playback halted; the loop buffer is retained.
  stopped;

  /// Maps a native `le_track_state` integer to a [TrackState].
  static TrackState fromCode(int code) => switch (code) {
    0 => TrackState.empty,
    1 => TrackState.recording,
    2 => TrackState.overdubbing,
    3 => TrackState.playing,
    4 => TrackState.stopped,
    _ => TrackState.empty,
  };
}

/// Where the current tempo came from (D7 precedence:
/// `external > (manual | tapped, last writer wins) > derived`).
///
/// Mirrors the native `le_tempo_source` enum.
enum TempoSource {
  /// No tempo has ever been set; [EngineSnapshot.tempoBpm] reads `0`.
  none,

  /// Set via `TempoControl.setTempo` (last writer wins against [tapped]).
  manual,

  /// Set via `TempoControl.tapTempo` (last writer wins against [manual]).
  tapped,

  /// Derived from a defining loop finalized with loop↔tempo sync on (D7).
  /// Goes with that loop (SEG-117): once every track is empty again the
  /// source is [none], and an undo of that clear brings it back.
  derived,

  /// Set by the selected MIDI clock source (`ClockSync.setClockSync`).
  external;

  /// Maps a native `le_tempo_source` integer to a [TempoSource]. Unknown
  /// values map to [TempoSource.none].
  static TempoSource fromCode(int code) => switch (code) {
    0 => TempoSource.none,
    1 => TempoSource.manual,
    2 => TempoSource.tapped,
    3 => TempoSource.derived,
    4 => TempoSource.external,
    _ => TempoSource.none,
  };
}

/// Musical quantization / click granularity.
///
/// Mirrors the native `le_grid_div` enum (`tempo_grid.h`). The note values
/// are ABSOLUTE — a [quarter] is a quarter note regardless of the current
/// time signature, since the grid's beat unit is the signature's denominator
/// note (see `tempo_grid.h`'s header doc).
enum GridDivision {
  /// No quantization grid (default).
  off,

  /// One bar.
  bar,

  /// A half note.
  half,

  /// A quarter note.
  quarter,

  /// An eighth note.
  eighth,

  /// A sixteenth note.
  sixteenth;

  /// The native `le_grid_div` integer for this division.
  int get code => switch (this) {
    GridDivision.off => 0,
    GridDivision.bar => 1,
    GridDivision.half => 2,
    GridDivision.quarter => 3,
    GridDivision.eighth => 4,
    GridDivision.sixteenth => 5,
  };

  /// Maps a native `le_grid_div` integer to a [GridDivision]. Unknown values
  /// map to [GridDivision.off].
  static GridDivision fromCode(int code) => switch (code) {
    0 => GridDivision.off,
    1 => GridDivision.bar,
    2 => GridDivision.half,
    3 => GridDivision.quarter,
    4 => GridDivision.eighth,
    5 => GridDivision.sixteenth,
    _ => GridDivision.off,
  };
}

/// When a record or overdub request over an existing loop takes effect
/// (accepted design, Length & quantize): the one product setting the
/// engine's quantize gate and musical division pair map to.
///
/// [immediately] is the gate off; every other value is the gate on with the
/// division that names it: [loopStart] waits for the loop top only, the rest
/// wait for the next boundary of that note value on the loop-locked grid.
/// The defining first recording never waits (it has no grid yet); its
/// count-in or Sound start is a separate Recording setting.
enum RecordTiming {
  /// The press acts now.
  immediately,

  /// The press waits for the next loop top.
  loopStart,

  /// The next bar boundary.
  bar,

  /// The next half note.
  half,

  /// The next quarter note.
  quarter,

  /// The next eighth note.
  eighth,

  /// The next sixteenth note.
  sixteenth;

  /// The timing the engine's gate and division pair mean.
  static RecordTiming of({
    required bool quantize,
    required GridDivision division,
  }) {
    if (!quantize) return RecordTiming.immediately;
    return switch (division) {
      GridDivision.off => RecordTiming.loopStart,
      GridDivision.bar => RecordTiming.bar,
      GridDivision.half => RecordTiming.half,
      GridDivision.quarter => RecordTiming.quarter,
      GridDivision.eighth => RecordTiming.eighth,
      GridDivision.sixteenth => RecordTiming.sixteenth,
    };
  }

  /// Whether the press waits at all (the engine's quantize gate).
  bool get quantize => this != RecordTiming.immediately;

  /// The musical division the press waits for; [GridDivision.off] for the
  /// loop top only, and for [immediately] (where the gate is off anyway).
  GridDivision get division => switch (this) {
    RecordTiming.immediately || RecordTiming.loopStart => GridDivision.off,
    RecordTiming.bar => GridDivision.bar,
    RecordTiming.half => GridDivision.half,
    RecordTiming.quarter => GridDivision.quarter,
    RecordTiming.eighth => GridDivision.eighth,
    RecordTiming.sixteenth => GridDivision.sixteenth,
  };

  /// A stable integer for persistence ([index] order; `0` = [immediately]).
  int get code => index;

  /// Maps a persisted [code] back; `null` for an unknown or absent value.
  static RecordTiming? fromCode(int? code) =>
      code != null && code >= 0 && code < RecordTiming.values.length
      ? RecordTiming.values[code]
      : null;

  /// Maps a persisted [name] back; `null` for an unknown or absent value.
  static RecordTiming? fromName(String? name) {
    for (final value in RecordTiming.values) {
      if (value.name == name) return value;
    }
    return null;
  }
}

/// The ordinary intent whose transient cancellation rules accompany a pair.
enum RecordStartEditKind {
  /// Count-in edits cancel countdowns, including a same-value edit.
  countIn,

  /// Sound-on cancels countdowns; Sound-off cancels waiting signal arms.
  sound,

  /// Startup/session restoration clears all recording-start transients.
  restore,
}

/// Click (metronome) audibility mode — a 4-value mode (Sheeran manual
/// §5.9.1) that gates WHEN the click voice sounds; WHERE it sounds is the
/// click output mask (`TempoControl.setClickOutput`, default no outputs).
///
/// Mirrors the native `le_click_mode` enum.
enum ClickMode {
  /// Never audible (count-ins still run, silently).
  off,

  /// Audible while any track records or overdubs.
  rec,

  /// Audible only during the DEFINING first-layer recording (including its
  /// count-in).
  recFirst,

  /// Audible whenever the transport plays or records.
  playRec;

  /// The native `le_click_mode` integer for this mode.
  int get code => switch (this) {
    ClickMode.off => 0,
    ClickMode.rec => 1,
    ClickMode.recFirst => 2,
    ClickMode.playRec => 3,
  };

  /// Maps a native `le_click_mode` integer to a [ClickMode]. Unknown values
  /// map to [ClickMode.off].
  static ClickMode fromCode(int code) => switch (code) {
    0 => ClickMode.off,
    1 => ClickMode.rec,
    2 => ClickMode.recFirst,
    3 => ClickMode.playRec,
    _ => ClickMode.off,
  };
}

/// The five architectural looper modes (B2a, D4/D10 —
/// `2026-07-22-feat-tempo-aware-looper-modes-plan.md`).
///
/// [multi] is today's behavior (independent per-track loops) and stays the
/// default. The other four values do not have their SEMANTICS implemented
/// yet — Sync's primary-track sync + divisions, Song's section sequencing,
/// Band's primary + quantized sections, and Free's per-track independent
/// clocks all land in later parts (B2b onward). This part is only the field
/// plus the D4 content-lock gate that guards switching it: the engine
/// silently rejects `LooperModeControl.setLooperMode` while any track has
/// content, and its audio path stays the [multi] behavior regardless of
/// which value is published.
///
/// This is a DIFFERENT axis from `InteractionMode` (record/mute — what a
/// track press does): the two names never coexist (D10) and must not be
/// confused with each other.
///
/// Mirrors the native `le_looper_mode` enum.
enum LooperMode {
  /// Every track runs on the one shared loop clock. The default.
  multi,

  /// Primary-track ("crown") sync: other tracks record as whole multiples or
  /// divisions of the primary track's length.
  sync,

  /// Section sequencing: a Play starts one section at a time, and while
  /// another plays it waits for that section's next lap edge (#1077).
  song,

  /// A primary track that keeps playing beneath section tracks, which are
  /// started and stopped on the primary's grid.
  band,

  /// Independent per-track clocks: each track loops at its own length.
  free;

  /// The native `le_looper_mode` integer for this mode.
  int get code => switch (this) {
    LooperMode.multi => 0,
    LooperMode.sync => 1,
    LooperMode.song => 2,
    LooperMode.band => 3,
    LooperMode.free => 4,
  };

  /// Maps a native `le_looper_mode` integer to a [LooperMode]. Unknown
  /// values map to [LooperMode.multi].
  static LooperMode fromCode(int code) => switch (code) {
    0 => LooperMode.multi,
    1 => LooperMode.sync,
    2 => LooperMode.song,
    3 => LooperMode.band,
    4 => LooperMode.free,
    _ => LooperMode.multi,
  };
}

/// The global Speed (#1179): every recorded track plays at [numer]/[denom]
/// of its recorded speed, its pitch following. The song clock, click and
/// capture are unaffected. Mirrors the native `le_engine_set_speed` factors.
enum SpeedFactor {
  /// Half speed, an octave down.
  half(1, 2),

  /// The recorded speed.
  normal(1, 1),

  /// Double speed, an octave up.
  twice(2, 1),

  /// Four times the speed, two octaves up.
  fourfold(4, 1),

  /// Eight times the speed, three octaves up.
  eightfold(8, 1);

  new(this.numer, this.denom);

  /// The factor's numerator.
  final int numer;

  /// The factor's denominator.
  final int denom;

  /// The native factor [numer]/[denom]; [normal] for 0/0, what an
  /// unconfigured engine publishes. Any other pair is a factor this build
  /// does not know, and is an [ArgumentError] rather than a silent [normal]:
  /// showing Normal while the engine plays another factor would claim a
  /// speed that is not sounding.
  static SpeedFactor fromRatio(int numer, int denom) {
    if (numer == 0 && denom == 0) return SpeedFactor.normal;
    for (final factor in values) {
      if (factor.numer == numer && factor.denom == denom) return factor;
    }
    throw ArgumentError('Unknown native speed factor $numer/$denom');
  }
}

/// What a song-tempo change does now (#1179 Audio & tempo follow). Mirrors
/// the native `le_tempo_follow_state`.
enum TempoFollowState {
  /// Nothing recorded uses the tempo: it changes freely.
  free,

  /// A change retimes the recorded tracks that follow the tempo.
  retimes,

  /// Locked: the loop has no bar grid to follow.
  noGrid,

  /// Locked: no track follows the tempo.
  noFollower,

  /// Locked while a track records, overdubs, is armed or launching, or a
  /// count-in runs.
  busy;

  /// Projects a native code; an unknown one reads [busy] (locked) rather
  /// than claiming a change would retime.
  static TempoFollowState fromCode(int code) => switch (code) {
    0 => TempoFollowState.free,
    1 => TempoFollowState.retimes,
    2 => TempoFollowState.noGrid,
    3 => TempoFollowState.noFollower,
    _ => TempoFollowState.busy,
  };
}

/// When a track's own effects are heard on the inputs it records (SEG-125).
/// Mirrors the native `LE_MONITOR_THROUGH_*` codes.
enum MonitorThrough {
  /// Never: the default.
  off,

  /// While the track is armed, waits to record or records.
  armed,

  /// While the track records or overdubs.
  recording;

  /// The native code.
  int get code => index;
}

/// What happens to a following track's pitch when a tempo change retimes it
/// (#1179). Mirrors the native Pitch setting's values.
enum PitchMode {
  /// The pitch stays: the take is time-stretched to the new span.
  unchanged(0),

  /// The pitch moves with the tempo ratio: faster raises it.
  followsSpeed(1);

  new(this.code);

  /// The native value.
  final int code;

  /// Projects a native value; anything but 1 reads [unchanged], the default.
  static PitchMode fromCode(int code) =>
      code == 1 ? PitchMode.followsSpeed : PitchMode.unchanged;
}

/// The note value Quantize moves a recorded loop's notes to (SEG-306); codes
/// mirror the native `le_quantize_note`.
enum LoopQuantizeNote {
  /// The loop plays as recorded.
  off(0),

  /// Quarter notes.
  quarter(1),

  /// Eighth notes.
  eighth(2),

  /// Eighth-note triplets.
  eighthTriplet(3),

  /// Sixteenth notes.
  sixteenth(4),

  /// Sixteenth-note triplets.
  sixteenthTriplet(5);

  new(this.code);

  /// The native value.
  final int code;

  /// Projects a native value; an unknown one reads [off].
  static LoopQuantizeNote fromCode(int code) =>
      values.firstWhere((note) => note.code == code, orElse: () => off);
}

/// A Quantize setting (SEG-306): notes move [amount] percent of the way to
/// the nearest line of [note].
@immutable
class LoopQuantize {
  /// Creates a setting.
  const new(this.note, {this.amount = 100});

  /// The loop plays as recorded.
  static const off = LoopQuantize(LoopQuantizeNote.off);

  /// The note value.
  final LoopQuantizeNote note;

  /// How far a note moves to its line, in percent: 0 to 100.
  final int amount;

  @override
  bool operator ==(Object other) =>
      other is LoopQuantize && note == other.note && amount == other.amount;

  @override
  int get hashCode => Object.hash(note, amount);

  @override
  String toString() => 'LoopQuantize(${note.name}, $amount%)';
}

/// What a track with Quantize sounds (SEG-306); codes mirror the native
/// `le_loop_quantize_state`.
enum LoopQuantizeState {
  /// The take as recorded: Quantize is off or bypassed, or the loop has no
  /// beat to move notes to.
  asPlayed(0),

  /// The corrected copy for the setting in force is still to come.
  preparing(1),

  /// The corrected copy sounds.
  corrected(2);

  new(this.code);

  /// The native value.
  final int code;

  /// Projects a native value; an unknown one reads [asPlayed].
  static LoopQuantizeState fromCode(int code) =>
      values.firstWhere((state) => state.code == code, orElse: () => asPlayed);
}

/// A track's Transpose (#1179): the pitch the player set (`stored`, -12..12
/// semitones) and the pitch actually sounding (`effective`). `effective` is 0
/// while the track's pitch-shifted render is pending or refused, and while
/// Transpose is bypassed, so a reader never claims a pitch the mix is not
/// playing.
typedef TransposePitch = ({int stored, int effective});

/// What a looper-mode change would do right now — the engine's answer to
/// `LooperModeControl.looperModeGate` (accepted design, slice 2).
enum LooperModeGate {
  /// The change applies as posted (also the answer for the current mode).
  open,

  /// A take or an overdub pass is being captured, or a count-in runs.
  capturing,

  /// An armed action has neither fired nor been cancelled.
  queued,

  /// The recorded spans do not fit the target mode: Multi needs equal spans,
  /// Sync and Band whole multiples or the played divisions of the primary.
  spans,

  /// Loops are playing: the change stops every playing track first.
  playing;

  /// Decodes the native `le_mode_gate` code.
  static LooperModeGate fromCode(int code) => switch (code) {
    0 => LooperModeGate.open,
    1 => LooperModeGate.capturing,
    2 => LooperModeGate.queued,
    3 => LooperModeGate.spans,
    4 => LooperModeGate.playing,
    _ => LooperModeGate.spans,
  };
}

/// What a lane plays (#1713): its heard image, the input chain's output
/// recorded with the take, or its clean take through its own chain.
enum LaneSource {
  /// The heard image where the live take has one (the default); a take
  /// without one plays clean through its chain.
  heard,

  /// The clean take through the lane's chain: a take whose effects were
  /// edited after it was recorded.
  clean;

  /// The native `LE_LANE_SOURCE_*` code.
  int get code => index;

  /// Decodes a native `LE_LANE_SOURCE_*` code; anything else reads as
  /// [heard], the engine's default.
  static LaneSource fromCode(int code) => code == 1 ? clean : heard;
}

/// An immutable per-lane projection of the native `le_lane_snapshot`.
///
/// A lane is a track's fundamental recordable unit: it records one hardware
/// input ([inputChannel], `-1` = none) into its own clean mono buffer and plays
/// that buffer — through its own effect chain — to the outputs in [outputMask].
@immutable
class LaneSnapshot {
  /// Creates a [LaneSnapshot].
  const new({
    required this.inputChannel,
    required this.outputMask,
    required this.volume,
    required this.muted,
    required this.lengthFrames,
    required this.rms,
    required this.peak,
    this.recoverable = false,
    this.pan = 0,
    this.heard = false,
    this.source = LaneSource.heard,
  });

  /// An empty lane recording no input.
  const new empty()
    : inputChannel = -1,
      outputMask = 0x3,
      volume = 1,
      muted = false,
      lengthFrames = 0,
      rms = 0,
      peak = 0,
      recoverable = false,
      pan = 0,
      heard = false,
      source = LaneSource.heard;

  /// Projects a native `le_lane_snapshot` into a [LaneSnapshot].
  factory fromNative(le_lane_snapshot native) => LaneSnapshot(
    inputChannel: native.input_channel,
    outputMask: native.output_mask,
    volume: native.volume,
    muted: native.muted != 0,
    lengthFrames: native.length_frames,
    rms: native.rms,
    peak: native.peak,
    recoverable: native.recoverable != 0,
    pan: native.pan,
    heard: native.heard != 0,
    source: LaneSource.fromCode(native.source),
  );

  /// Hardware input channel this lane records (`-1` = none).
  final int inputChannel;

  /// Bitmask of hardware output channels this lane plays to (bit c => out c).
  final int outputMask;

  /// Playback gain in `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above unity).
  final double volume;

  /// Whether the lane is muted.
  final bool muted;

  /// Captured length of this lane's buffer in frames.
  final int lengthFrames;

  /// RMS level for the most recent block, in `0..1`.
  final double rms;

  /// Peak level for the most recent block, in `0..1`.
  final double peak;

  /// Whether this lane holds captured audio that is still live or restorable
  /// (clear-restore shadow / redo stack) — the engine-owned per-lane "holds
  /// content" signal (#595).
  ///
  /// [lengthFrames] cannot answer this: the engine's shared write head
  /// publishes the same growing length onto every active lane of a track, so
  /// a lane that recorded nothing still reads the full loop length — and a
  /// cleared-with-restore take reads `0` while its audio is one undo away.
  final bool recoverable;

  /// The lane's pan, `-1` (left) .. `1` (right), `0` centre — see
  /// `EngineRouting.setLanePan` for the balance law.
  final double pan;

  /// Whether the live take holds a heard image (#1713), the input chain's
  /// output captured while it recorded. The lane plays it while [source] is
  /// [LaneSource.heard].
  final bool heard;

  /// What the lane plays (`EffectsControl.setLaneSource`).
  final LaneSource source;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LaneSnapshot &&
          runtimeType == other.runtimeType &&
          inputChannel == other.inputChannel &&
          outputMask == other.outputMask &&
          volume == other.volume &&
          muted == other.muted &&
          lengthFrames == other.lengthFrames &&
          rms == other.rms &&
          peak == other.peak &&
          recoverable == other.recoverable &&
          pan == other.pan &&
          heard == other.heard &&
          source == other.source;

  @override
  int get hashCode => Object.hash(
    inputChannel,
    outputMask,
    volume,
    muted,
    lengthFrames,
    rms,
    peak,
    recoverable,
    pan,
    heard,
    source,
  );
}

/// The action queued for a track at the shared stopped-launch deadline.
enum PendingLaunchAction {
  /// Starts a fresh recording.
  record,

  /// Resumes existing audio.
  play,

  /// Starts an overdub over existing audio.
  overdub;

  /// Decodes native membership; zero means no pending launch.
  static PendingLaunchAction? fromCode(int code) => switch (code) {
    1 => record,
    2 => play,
    3 => overdub,
    _ => null,
  };
}

/// How `AudioEngine.stopTrackWhen` stops a track (SEG-201).
enum TrackStop {
  /// At once.
  now,

  /// At the end of the pass it plays.
  end,

  /// Faded out.
  fade;

  /// The native `le_stop_when` code.
  int get code => index;
}

/// The start or the stop that waits on a track (SEG-201).
enum TrackWait {
  /// A Play waits for the loop's next top.
  start,

  /// A stop waits for the end of the track's pass.
  end,

  /// A stop fades the track out.
  fade;

  /// Decodes the native `le_track_transport_wait`; null for none.
  static TrackWait? fromCode(int code) => switch (code) {
    1 => start,
    2 => end,
    3 => fade,
    _ => null,
  };
}

/// One coherent native Fade envelope and its material identity.
@immutable
class FadeImage {
  /// Creates one coherent, source-owned envelope image.
  const new({
    this.amount = 1,
    this.target = 1,
    this.fullTravelSeconds = 0,
    this.lifetime = 0,
    this.generation = 0,
  });

  /// Current multiplier, independent of saved Mixer gain.
  final double amount;

  /// Destination multiplier.
  final double target;

  /// Seconds for a full traversal; zero denotes a stationary image.
  final double fullTravelSeconds;

  /// Native configuration identity.
  final int lifetime;

  /// Native recorded-material identity within that configuration.
  final int generation;

  /// Fading or faded below full level: what Fade feedback reports. Says
  /// nothing about audibility (a stopped or muted track may be attenuated).
  bool get attenuated => amount < 1 || amount != target;
  @override
  bool operator ==(Object other) =>
      other is FadeImage &&
      amount == other.amount &&
      target == other.target &&
      fullTravelSeconds == other.fullTravelSeconds &&
      lifetime == other.lifetime &&
      generation == other.generation;
  @override
  int get hashCode =>
      Object.hash(amount, target, fullTravelSeconds, lifetime, generation);
}

/// An immutable per-track projection of the native `le_track_snapshot`.
///
/// A track is a multi-lane container: it owns the transport (state, multiple,
/// undo/redo depth) and its [lanes]. The scalar [volume]/[muted]/[lengthFrames]/
/// [rms]/[peak]/[inputMask]/[outputMask] fields mirror lane 0 for back-compat
/// single-lane accessors; per-lane state lives in [lanes].
@immutable
class TrackSnapshot {
  /// Creates a [TrackSnapshot].
  const new({
    required this.state,
    required this.volume,
    required this.muted,
    required this.lengthFrames,
    required this.undoDepth,
    required this.rms,
    required this.peak,
    this.fade = const FadeImage(),
    this.fadeRevision = 0,
    this.clearRestore = false,
    this.redoDepth = 0,
    this.peelDepth = 0,
    this.historySeq = 0,
    this.multiple = 1,
    this.syncDivisor = 0,
    this.inputMask = 0x1,
    this.outputMask = 0x3,
    this.layerInFlight = false,
    this.pending = false,
    this.pendingLaunch,
    this.countInCancelGrace = false,
    this.lengthPresetBars = 0,
    this.oneShot = false,
    this.settledTakeId = 0,
    this.positionFrames = 0,
    this.captureFrames = 0,
    this.captureTargetFrames = 0,
    this.captureVizPoints = 0,
    this.wait,
    this.waitProgress = 0,
    this.waitFrames = 0,
    this.pendingTrigger = -1,
    this.quantizeOverride,
    this.quantizeDivOverride,
    this.overdubFeedbackOverride,
    this.solo = false,
    this.imageRevision = 0,
    this.peakL = 0,
    this.peakR = 0,
    this.reversed = false,
    this.headRate = 1,
    this.transpose = (stored: 0, effective: 0),
    this.lengthHistoryRefusals = 0,
    this.takeSnaps = 0,
    this.followTempoOverride,
    this.pitchModeOverride,
    this.loopQuantizeOverride,
    this.loopQuantizeState = LoopQuantizeState.asPlayed,
    this.pitchEffectiveCents = 0,
    this.spanFrames = 0,
    this.anchorLap = 0,
    this.lanes = const <LaneSnapshot>[],
  });

  /// An empty track.
  const new empty()
    : fade = const FadeImage(),
      fadeRevision = 0,
      state = TrackState.empty,
      volume = 1,
      muted = false,
      lengthFrames = 0,
      undoDepth = 0,
      clearRestore = false,
      redoDepth = 0,
      peelDepth = 0,
      historySeq = 0,
      rms = 0,
      peak = 0,
      multiple = 1,
      syncDivisor = 0,
      inputMask = 0x1,
      outputMask = 0x3,
      layerInFlight = false,
      pending = false,
      pendingLaunch = null,
      countInCancelGrace = false,
      lengthPresetBars = 0,
      oneShot = false,
      settledTakeId = 0,
      positionFrames = 0,
      captureFrames = 0,
      captureTargetFrames = 0,
      captureVizPoints = 0,
      wait = null,
      waitProgress = 0,
      waitFrames = 0,
      pendingTrigger = -1,
      quantizeOverride = null,
      quantizeDivOverride = null,
      overdubFeedbackOverride = null,
      solo = false,
      imageRevision = 0,
      peakL = 0,
      peakR = 0,
      reversed = false,
      headRate = 1,
      transpose = (stored: 0, effective: 0),
      lengthHistoryRefusals = 0,
      takeSnaps = 0,
      followTempoOverride = null,
      pitchModeOverride = null,
      loopQuantizeOverride = null,
      loopQuantizeState = LoopQuantizeState.asPlayed,
      pitchEffectiveCents = 0,
      spanFrames = 0,
      anchorLap = 0,
      lanes = const <LaneSnapshot>[];

  /// Projects a native `le_track_snapshot` into a [TrackSnapshot].
  ///
  /// [lanes] are read separately (via `le_engine_get_lane`, one per active
  /// lane) because this ffi version cannot index a native struct array; their
  /// length is `native.lane_count`.
  factory fromNative(
    le_track_snapshot native, [
    List<LaneSnapshot> lanes = const [],
  ]) => TrackSnapshot(
    fade: FadeImage(
      amount: native.fade.amount,
      target: native.fade.target,
      fullTravelSeconds: native.fade.full_travel_seconds,
      lifetime: native.fade.lifetime,
      generation: native.fade.generation,
    ),
    fadeRevision: native.fade_revision,
    state: TrackState.fromCode(native.state),
    volume: native.volume,
    muted: native.muted != 0,
    lengthFrames: native.length_frames,
    undoDepth: native.undo_depth,
    clearRestore: native.clear_restore != 0,
    redoDepth: native.redo_depth,
    peelDepth: native.peel_depth,
    historySeq: native.history_seq,
    rms: native.rms,
    peak: native.peak,
    multiple: native.multiple,
    syncDivisor: native.sync_divisor,
    inputMask: native.input_mask,
    outputMask: native.output_mask,
    layerInFlight: native.layer_in_flight != 0,
    pending: native.pending != 0,
    pendingLaunch: PendingLaunchAction.fromCode(native.pending_launch),
    countInCancelGrace: native.count_in_cancel_grace != 0,
    lengthPresetBars: native.length_preset_bars,
    oneShot: native.one_shot != 0,
    settledTakeId: native.settled_take_id,
    positionFrames: native.position_frames,
    captureFrames: native.capture_frames,
    captureTargetFrames: native.capture_target_frames,
    captureVizPoints: native.capture_viz_points,
    wait: TrackWait.fromCode(native.transport_wait),
    waitProgress: native.transport_wait_progress,
    waitFrames: native.transport_wait_frames,
    pendingTrigger: native.pending_trigger,
    quantizeOverride: native.quantize_override < 0
        ? null
        : native.quantize_override != 0,
    quantizeDivOverride: native.quantize_div_override < 0
        ? null
        : GridDivision.fromCode(native.quantize_div_override),
    overdubFeedbackOverride: native.overdub_feedback_override < 0
        ? null
        : native.overdub_feedback_override,
    solo: native.solo != 0,
    reversed: native.reversed != 0,
    headRate: native.head_rate_milli / 1000,
    transpose: (
      stored: native.transpose_st,
      effective: native.transpose_effective_st,
    ),
    lengthHistoryRefusals: native.length_history_refusals,
    takeSnaps: native.take_snaps,
    followTempoOverride: native.follow_override < 0
        ? null
        : native.follow_override != 0,
    pitchModeOverride: native.pitch_override < 0
        ? null
        : PitchMode.fromCode(native.pitch_override),
    loopQuantizeOverride: native.loop_quantize < 0
        ? null
        : LoopQuantize(
            LoopQuantizeNote.fromCode(native.loop_quantize),
            amount: native.loop_quantize_amount,
          ),
    loopQuantizeState: LoopQuantizeState.fromCode(native.loop_quantize_state),
    pitchEffectiveCents: native.pitch_effective_cents,
    spanFrames: native.span_frames,
    anchorLap: native.anchor_lap,
    imageRevision: native.image_revision,
    peakL: native.peak_l,
    peakR: native.peak_r,
    lanes: lanes,
  );

  /// Complete callback-published Fade image.
  final FadeImage fade;

  /// Whether the track reads its recorded material backward (Reverse,
  /// #1162). Callback-owned like [fade]: published with every accepted
  /// `toggleReverse`/`installReverse`, reset to forward with the material.
  final bool reversed;

  /// The track's effective read rate in source frames per song frame (Speed,
  /// #1179): 0.5 at 1/2x, 8 at 8x. Its position moves at this rate, and its
  /// pitch follows it.
  final double headRate;

  /// The track's Transpose, stored and sounding (#1179). Callback-owned like
  /// [reversed]: published with every accepted step or install, reset to 0
  /// with the material.
  final TransposePitch transpose;

  /// How many Undo or Redo taps on this track's length edits did nothing
  /// (#1168): the length no longer fit the rig, or a tap queued behind an
  /// overdub stopped at a length edit. Counted since the engine was created
  /// and never reset; the host reports each increase.
  final int lengthHistoryRefusals;

  /// How many free first takes on this track closed on their own beat
  /// rather than where they were pressed (SEG-226). Counted since the engine
  /// was configured and never reset; the host says each increase once.
  final int takeSnaps;

  /// This track's Follow tempo override (#1179): null inherits
  /// [EngineSnapshot.followTempo], true follows, false keeps its recorded
  /// speed.
  final bool? followTempoOverride;

  /// This track's Pitch override (#1179): null inherits
  /// [EngineSnapshot.pitchMode].
  final PitchMode? pitchModeOverride;

  /// This track's Quantize setting (SEG-306): null inherits
  /// [EngineSnapshot.loopQuantize].
  final LoopQuantize? loopQuantizeOverride;

  /// What the track sounds with its Quantize setting.
  final LoopQuantizeState loopQuantizeState;

  /// The pitch a tempo retime puts on what the track sounds now, in cents
  /// (#1179): 0 at its own tempo, while the pitch bridge keeps the pitch
  /// until its time-stretched render lands (#1675) and once that render
  /// plays; the tempo ratio's shift with [PitchMode.followsSpeed]. Speed and
  /// Transpose are not included.
  final int pitchEffectiveCents;

  /// The shared-clock length this track's take was laid down against once a
  /// retime moved the clock (#1179), 0 for the clock in force. A Session
  /// saves it so a recall reads every take at its own ratio.
  final int spanFrames;

  /// The lap the take was played on (#854): the master lap, counted from the
  /// rig's lap 0 and reduced modulo [multiple], that its first lap plays on.
  /// 0 for a take of one base loop, a Sync division and an empty track. A
  /// Session saves it so a recall plays every take where it was played.
  final int anchorLap;

  /// Sequence of the coherent native tuple publication.
  final int fadeRevision;

  /// State-machine phase.
  final TrackState state;

  /// Playback gain in `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above unity).
  final double volume;

  /// Whether the track is muted.
  final bool muted;

  /// Captured length in frames (equals `multiple` × the master length).
  final int lengthFrames;

  /// Track length in whole base loops (`>= 1`); `> 1` for a loop multiple.
  final int multiple;

  /// A Sync/Band division of the base loop (`2` or `4`), else `0`; while
  /// nonzero [multiple] is an inert `1`.
  final int syncDivisor;

  /// Available undo steps (overdub layers).
  final int undoDepth;

  /// Whether the next undo on this track restores a take cleared via
  /// `clearUndoable` rather than peeling an overdub layer.
  ///
  /// A cleared track reports [undoDepth] 0 — its erased take's layers are held
  /// but not peelable until the restore point above them is undone — so this is
  /// what says "undo would do something" there.
  final bool clearRestore;

  /// Available redo steps.
  final int redoDepth;

  /// Overdub layers `peel` can still remove: the layers above the newest
  /// history entry that is neither an overdub nor a peel. 0 on an empty or
  /// cleared track, like [undoDepth]. A peel keeps [undoDepth] constant while
  /// a layer disappears, so the layer count derives from this.
  final int peelDepth;

  /// Where the edit the next undo on this track takes back stands in the
  /// engine's history order (#1707): numbered when it was filed, and again
  /// when a redo files it back. 0 with nothing to undo but the take itself.
  /// Larger is newer, across every track.
  final int historySeq;

  /// Whether an overdub undo layer is still being captured or drained (the
  /// punch-tail window). Session capture waits this out before exporting.
  final bool layerInFlight;

  /// Whether a quantized/signal-triggered record arm is waiting to fire.
  final bool pending;

  /// This track’s action waiting for the shared Count-in downbeat.
  final PendingLaunchAction? pendingLaunch;

  /// A just-committed Count-in member can be canceled in the next drain.
  /// This does not mean the launch is still pending.
  final bool countInCancelGrace;

  /// The DEFINING-recording length preset (A6, D17): `0` = AUTO, `1..64` =
  /// fixed N bars. Inert on a track that already has content; applies to the
  /// next defining recording only. See `TempoControl.setTrackLengthPreset`.
  final int lengthPresetBars;

  /// One Shot (song-mode-spec.md §2, B4/B5c): when `true`, this track plays
  /// once and then stops instead of looping. Settable in any looper mode via
  /// `LooperModeControl.setOneShot`, and active in all five modes. A per-track SETTING, not content — survives a clear/
  /// undo-to-empty and a mode switch, but resets to `false` on a fresh
  /// (re)start of the engine (unlike [lengthPresetBars]'s live behavior,
  /// which persists — see `LooperRepository`'s re-apply cache for the
  /// Dart-side mirror of this reset).
  final bool oneShot;

  /// The monotonic id of this track's currently-SETTLED take (#819): the take
  /// the last `RECORD_END` on this channel finalized. `0` when the track has
  /// never finalized a take this session. The performance-capture pipeline
  /// stamps it onto the disarm manifest's lane-0 entry as `takeId` so the
  /// offline renderer anchors the settled image by take identity rather than by
  /// ordinal position.
  final int settledTakeId;

  /// This track's own playhead in frames within its own [lengthFrames] — the
  /// engine has already applied the mode's position rule (a multiple's segment,
  /// a Sync division's folded phase, a Free/Song track's private clock), so
  /// `positionFrames / lengthFrames` is the track's progress. While recording
  /// it is the write head instead. `0` for an empty or never-played track.
  final int positionFrames;

  /// Frames captured by the take in flight since its press (#1936); 0 unless
  /// the track is recording. A take over a master counts from its own start,
  /// where [positionFrames] is the write head locked to the master's phase.
  final int captureFrames;

  /// Where the take in flight ends by itself (#1936): an armed length preset
  /// or a fixed multiple of the master loop, in frames. 0 when only a press
  /// ends it (Auto, Sync, a free take) and when the track is not recording.
  final int captureTargetFrames;

  /// How many of the track's waveform buckets hold the take in flight
  /// (#1936); 0 unless recording. Toward a target the buckets span the
  /// target; without one they span what is captured so far, or over a
  /// master the 1, 2, 4 or 8 loops the take has reached, each frame at its
  /// place in the loop.
  final int captureVizPoints;

  /// The start or the stop waiting on this track (SEG-201), or null.
  final TrackWait? wait;

  /// How much of [wait] has gone, below 1: the wait ends by landing.
  final double waitProgress;

  /// The frames until [wait] lands, 0 with none. A stop of the whole rig ends
  /// with one track's pass, which every track it takes along counts to.
  final int waitFrames;

  /// What the arm reported by [pending] waits for: `0` the quantize grid,
  /// `1` a signal at the recording input (Sound start), `2` a Band section
  /// toggle at the primary's loop top; `-1` while nothing is pending.
  final int pendingTrigger;

  /// This track's quantize gate override (slice 2b): `null` inherits the
  /// global gate, `false` forces the press immediate, `true` forces it to
  /// wait. Read back from the coherent engine timing snapshot.
  final bool? quantizeOverride;

  /// This track's musical division override (slice 2b): `null` inherits the
  /// global division. Read back from the same coherent timing snapshot as
  /// [quantizeOverride].
  final GridDivision? quantizeDivOverride;

  /// This track's overdub feedback override in `0..1` (slice 2b): `null`
  /// inherits the global coefficient. Read back from the engine
  /// (`LooperTransport.setTrackOverdubFeedback`).
  final double? overdubFeedbackOverride;

  /// RMS level for the most recent block, in `0..1`.
  final double rms;

  /// The track's meter peak, in `0..1`: a block's peak at once, otherwise
  /// falling 11.8 dB/s (SEG-114; see [EngineSnapshot.outputPeak]).
  final double peak;

  /// Whether this track is soloed (`EngineRouting.setTrackSolo`). While any
  /// track is soloed only soloed tracks route; independent of [muted].
  final bool solo;

  /// Generation of the image actually applied at the last capture start.
  final int imageRevision;

  /// The track's absolute meter peak on the left side, read after volume,
  /// pan and track FX, before output folding/master bus. Peaks can exceed
  /// unity. Falls to `0` once no enabled route is audible (a meter peak, see
  /// [EngineSnapshot.outputPeak]).
  /// Unlike [peak] (the dry loop content) this follows the fader.
  final double peakL;

  /// The right-side counterpart of [peakL].
  final double peakR;

  /// Lane 0's recorded input as a bitmask (`1 << inputChannel`, or `0` when
  /// lane 0 records no input). Mirrors lane 0; per-lane inputs are in [lanes].
  final int inputMask;

  /// Bitmask of hardware output channels this track plays to (bit c => out c).
  /// Mirrors lane 0.
  final int outputMask;

  /// Per-lane snapshots, in lane order.
  ///
  /// Populated by the native engine's `snapshot()` with one entry per active
  /// lane (read via `le_engine_get_lane`); empty in synthetic snapshots such as
  /// [TrackSnapshot.empty].
  final List<LaneSnapshot> lanes;

  /// The number of active lanes (equals [lanes] length).
  int get laneCount => lanes.length;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackSnapshot &&
          runtimeType == other.runtimeType &&
          state == other.state &&
          volume == other.volume &&
          muted == other.muted &&
          lengthFrames == other.lengthFrames &&
          multiple == other.multiple &&
          syncDivisor == other.syncDivisor &&
          undoDepth == other.undoDepth &&
          redoDepth == other.redoDepth &&
          peelDepth == other.peelDepth &&
          historySeq == other.historySeq &&
          rms == other.rms &&
          peak == other.peak &&
          inputMask == other.inputMask &&
          outputMask == other.outputMask &&
          layerInFlight == other.layerInFlight &&
          pending == other.pending &&
          pendingLaunch == other.pendingLaunch &&
          countInCancelGrace == other.countInCancelGrace &&
          lengthPresetBars == other.lengthPresetBars &&
          oneShot == other.oneShot &&
          settledTakeId == other.settledTakeId &&
          positionFrames == other.positionFrames &&
          captureFrames == other.captureFrames &&
          captureTargetFrames == other.captureTargetFrames &&
          captureVizPoints == other.captureVizPoints &&
          wait == other.wait &&
          waitProgress == other.waitProgress &&
          waitFrames == other.waitFrames &&
          pendingTrigger == other.pendingTrigger &&
          quantizeOverride == other.quantizeOverride &&
          quantizeDivOverride == other.quantizeDivOverride &&
          overdubFeedbackOverride == other.overdubFeedbackOverride &&
          solo == other.solo &&
          imageRevision == other.imageRevision &&
          peakL == other.peakL &&
          peakR == other.peakR &&
          reversed == other.reversed &&
          headRate == other.headRate &&
          transpose == other.transpose &&
          lengthHistoryRefusals == other.lengthHistoryRefusals &&
          takeSnaps == other.takeSnaps &&
          followTempoOverride == other.followTempoOverride &&
          pitchModeOverride == other.pitchModeOverride &&
          loopQuantizeOverride == other.loopQuantizeOverride &&
          loopQuantizeState == other.loopQuantizeState &&
          pitchEffectiveCents == other.pitchEffectiveCents &&
          spanFrames == other.spanFrames &&
          anchorLap == other.anchorLap &&
          _listEquals(lanes, other.lanes);

  @override
  int get hashCode => Object.hashAll([
    state,
    volume,
    muted,
    lengthFrames,
    multiple,
    syncDivisor,
    undoDepth,
    redoDepth,
    peelDepth,
    historySeq,
    rms,
    peak,
    inputMask,
    outputMask,
    layerInFlight,
    pending,
    pendingLaunch,
    countInCancelGrace,
    lengthPresetBars,
    oneShot,
    settledTakeId,
    positionFrames,
    captureFrames,
    captureTargetFrames,
    captureVizPoints,
    wait,
    waitProgress,
    waitFrames,
    pendingTrigger,
    quantizeOverride,
    quantizeDivOverride,
    overdubFeedbackOverride,
    solo,
    imageRevision,
    peakL,
    peakR,
    reversed,
    headRate,
    transpose,
    lengthHistoryRefusals,
    takeSnaps,
    followTempoOverride,
    pitchModeOverride,
    loopQuantizeOverride,
    loopQuantizeState,
    pitchEffectiveCents,
    spanFrames,
    anchorLap,
    Object.hashAll(lanes),
  ]);
}

/// Why a performance take stopped (#1198). Mirrors the native
/// `le_perf_stop_reason`.
enum PerfStopReason {
  /// The take is running, or none has run.
  none,

  /// Stopped by a disarm.
  disarm,

  /// The audio device changed while armed.
  deviceChanged,

  /// A write failed; the sidecar says `disk_full`.
  writeFailed,

  /// The destination reached its reserve; every stream ends at the last
  /// whole frame it could hold.
  reserveReached,

  /// A capture ring overflowed because the storage fell behind; the take ends
  /// at the first frame it could not keep.
  slowStorage,

  /// Nothing happened for `PerfTarget.idleStopSeconds` (#1767): no logged
  /// event and no input over the playing level. Everything recorded is
  /// kept.
  idle,

  /// The take reached its longest length (`PerfTarget.maxSeconds`, or what
  /// the rendered master stem can hold), and every stream ends there.
  lengthLimit;

  /// The reason for the native value [value], [none] for one this build
  /// does not know.
  static PerfStopReason fromNative(int value) =>
      value >= 0 && value < values.length ? values[value] : none;
}

/// A class of real device dropout, as counted by [CallbackWindowStats.xruns].
///
/// Mirrors the native `le_xrun_kind`; the ordinals are the array indices the
/// engine tallies into, so the order is load-bearing.
enum XrunKind {
  /// `snd_pcm_writei` returned `-EPIPE`: the card ran out of audio to play.
  playbackUnderrun,

  /// `snd_pcm_readi` returned `-EPIPE`: we did not read capture in time.
  captureOverrun,

  /// The slipped-playback drop+prepare resync — a stream that fell behind the
  /// hardware pointer with no XRUN raised, resynced by the ALSA backend.
  playbackResync,

  /// A device driver's own overload notification; no backend in this build
  /// reports one.
  backendOverload,
}

/// One accumulation window of audio-callback telemetry (native issue #722).
///
/// The audio callback measuring its own lateness: how long each device callback
/// took against the period budget, how far apart consecutive callbacks arrived,
/// and how many real backend dropouts happened. The pure-Dart projection of
/// `le_cb_window_snapshot`.
///
/// Two windows are published side by side on [CallbackTelemetry] — one for the
/// whole device session and one reset by every performance arm — because the
/// question this instrument exists to answer is comparative: is the callback
/// worse *while a capture is armed*? Counts subtract ([periods],
/// [latePeriods], [gapEvents], [xruns]); maxima do not, which is why both
/// windows report their own.
@immutable
class CallbackWindowStats {
  /// Creates a [CallbackWindowStats].
  const new({
    this.calls = 0,
    this.periods = 0,
    this.latePeriods = 0,
    this.gapEvents = 0,
    this.maxUs = 0,
    this.meanUs = 0,
    this.maxGapUs = 0,
    this.buckets = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.xruns = const [0, 0, 0, 0],
    this.overSharePeriods = 0,
  });

  /// Projects a native `le_cb_window_snapshot`.
  factory fromNative(le_cb_window_snapshot native) => CallbackWindowStats(
    calls: native.calls,
    periods: native.periods,
    latePeriods: native.late_periods,
    gapEvents: native.gap_events,
    maxUs: native.max_us,
    meanUs: native.mean_us,
    maxGapUs: native.max_gap_us,
    buckets: [for (var i = 0; i < LE_CB_BUCKETS; i++) native.buckets[i]],
    xruns: [for (var i = 0; i < LE_XRUN_KINDS; i++) native.xruns[i]],
    overSharePeriods: native.over_share_periods,
  );

  /// The all-zero window: no device has run, so nothing was measured.
  static const CallbackWindowStats empty = CallbackWindowStats();

  /// Device callbacks observed in this window — raw context, never judged.
  ///
  /// Not the unit of measurement: a duplex loop typically services one
  /// hardware period with several back-to-back callbacks, so lateness is
  /// judged per [periods], not per call.
  final int calls;

  /// Period services completed: runs of consecutive callbacks summing to at
  /// least one hardware period of frames.
  ///
  /// This is the unit everything below is measured in. Judging a single
  /// sub-period callback would be wrong in both directions — against a whole
  /// period it under-reports, and against its own `frames / rate` it ignores
  /// the engine's fixed per-block cost and calls healthy hardware late.
  final int periods;

  /// Services whose total duration exceeded the deadline for the frames they
  /// covered: the engine did not finish a period's work inside a period.
  ///
  /// The number to read — this is what a dropout is made of. **Zero on healthy
  /// hardware.**
  final int latePeriods;

  /// Consecutive callback *entries* more than 1.5 **nominal periods** apart:
  /// the callback stream stalled. The derived starvation signal, and the only
  /// one available on CoreAudio, where the backend reports no xruns.
  ///
  /// **Read this together with [latePeriods], never alone.** An entry-to-entry
  /// span contains the previous callback's own duration, so this says the
  /// stream stalled — not whose fault it was. It moves *alone* when the device
  /// starved us (we returned promptly and it still came back late), which is
  /// the reading worth acting on; but any single callback running longer than
  /// 1.5 nominal periods forces a gap on the next entry by arithmetic, so an
  /// overloaded engine moves both. The two are coupled, not independent.
  ///
  /// Never double-counted against [xruns]: a gap arriving just after a counted
  /// backend recovery is suppressed, so one physical dropout is counted once.
  /// That suppressor excuses backend recoveries only — it does not excuse our
  /// own overrun, which is why the coupling above stands.
  ///
  /// **Zero on healthy hardware**, including on a duplex loop that services a
  /// period in a burst and then waits, and across a device reroute or a system
  /// audio interruption (those break the timeline rather than register a gap).
  final int gapEvents;

  /// Worst period-service duration in this window, in microseconds.
  final int maxUs;

  /// Mean period-service duration in this window, in microseconds.
  final int meanUs;

  /// Worst entry-to-entry gap in this window, in microseconds; `0` when none
  /// exceeded the 1.5-period threshold.
  final int maxGapUs;

  /// Duration histogram, `LE_CB_BUCKETS` (8) wide. Bucket `i` counts period
  /// services whose duration fell in `[i/8, (i+1)/8)` of their deadline; the
  /// last bucket is open-ended and so also holds every over-budget service.
  ///
  /// This is what separates "one huge stall" from "many marginal ones" — the
  /// same [latePeriods] with completely different causes. It is also the CPU
  /// headroom readout: mass in bucket 2 means the engine uses about a quarter
  /// of each period.
  final List<int> buckets;

  /// Real backend dropouts, indexed by [XrunKind.index]: the per-class
  /// breakdown of `EngineStatus.xrunCount`.
  ///
  /// Over the session window these add up to that total for every class the
  /// native build recognises — which is every class a shipping backend
  /// produces, so the sum holds today. It is not promised for all time: a
  /// dropout reported with a class outside [XrunKind] still increments the flat
  /// total (it was a real dropout) but lands in no bucket here, deliberately —
  /// folding it into an existing class would corrupt the breakdown, and
  /// dropping it would under-report reality.
  final List<int> xruns;

  /// Services longer than the effects budget's share of their deadline (77 %,
  /// `kFxBudgetShare`): blocks the effects admission promises never happen
  /// (#1515). Every late period is one of these too. The share is set so the
  /// p99.9 service fits it (#1724), so a rig the admission let in can still
  /// show a few of these an hour; a steady count means the rig is over.
  final int overSharePeriods;

  /// Dropouts of [kind] in this window.
  int xrunsOf(XrunKind kind) =>
      kind.index < xruns.length ? xruns[kind.index] : 0;

  /// Every dropout class summed.
  int get xrunTotal => xruns.fold(0, (a, b) => a + b);

  /// Whether anything at all went wrong in this window: a missed deadline, a
  /// starved device, or a backend dropout. `false` on healthy hardware.
  bool get hasTrouble => latePeriods > 0 || gapEvents > 0 || xrunTotal > 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CallbackWindowStats &&
          runtimeType == other.runtimeType &&
          calls == other.calls &&
          periods == other.periods &&
          latePeriods == other.latePeriods &&
          gapEvents == other.gapEvents &&
          maxUs == other.maxUs &&
          meanUs == other.meanUs &&
          maxGapUs == other.maxGapUs &&
          _listEquals(buckets, other.buckets) &&
          _listEquals(xruns, other.xruns) &&
          overSharePeriods == other.overSharePeriods;

  @override
  int get hashCode => Object.hash(
    calls,
    periods,
    latePeriods,
    gapEvents,
    maxUs,
    meanUs,
    maxGapUs,
    Object.hashAll(buckets),
    Object.hashAll(xruns),
    overSharePeriods,
  );

  @override
  String toString() =>
      'CallbackWindowStats(calls: $calls, periods: $periods, '
      'late: $latePeriods, over share: $overSharePeriods, '
      'gaps: $gapEvents, max: ${maxUs}us, mean: ${meanUs}us, '
      'xruns: $xrunTotal)';
}

/// Both telemetry windows plus the deadline they were judged against — the
/// whole of the audio callback's self-measurement (native issue #722).
///
/// Read by `AudioEngine.callbackTelemetry()`, **on demand**, through its own
/// native entry point and deliberately NOT carried on [EngineSnapshot]. That
/// object is rebuilt at render rate and feeds `LooperState`'s equality gate; a
/// counter that ticks on every audio callback can never compare equal, so
/// shipping it there would defeat the dedupe, re-materialize and re-broadcast
/// the entire looper state 60 times a second on an idle rig, and allocate the
/// histogram lists on every tick — CPU pressure manufactured by the very
/// instrument that exists to find CPU pressure. A diagnostic is pulled when
/// someone asks, not pushed into the render loop.
///
/// **On healthy hardware every judged field reads zero**:
/// [CallbackWindowStats.latePeriods], [CallbackWindowStats.gapEvents],
/// [CallbackWindowStats.maxGapUs] and [CallbackWindowStats.xruns] — with the
/// histogram sitting in the low buckets. That is a design constraint, not a
/// hope: an instrument that cries wolf on a working rig is worse than none.
@immutable
class CallbackTelemetry {
  /// Creates a [CallbackTelemetry].
  const new({
    this.budgetUs = 0,
    this.session = CallbackWindowStats.empty,
    this.armed = CallbackWindowStats.empty,
  });

  /// Projects a native `le_callback_telemetry`.
  factory fromNative(le_callback_telemetry native) => CallbackTelemetry(
    budgetUs: native.budget_us,
    session: CallbackWindowStats.fromNative(native.session),
    armed: CallbackWindowStats.fromNative(native.armed),
  );

  /// Nothing measured: no device has run.
  static const CallbackTelemetry empty = CallbackTelemetry();

  /// The nominal period deadline in microseconds — `bufferFrames / sampleRate`
  /// — which is what a period service is judged against and what the gap
  /// detector is measured in. `0` when no device has been opened, which is also
  /// the "nothing is being measured" state.
  final int budgetUs;

  /// Telemetry for the whole device session, cleared on every fresh start —
  /// in lockstep with `EngineStatus.xrunCount`, which this window's
  /// [CallbackWindowStats.xruns] break down (see there for the one case where
  /// the breakdown can add up to less than the total).
  final CallbackWindowStats session;

  /// The same telemetry since the most recent performance arm.
  ///
  /// The armed-vs-unarmed comparison #722 exists to make: the count fields
  /// subtract from [session] to give the unarmed control, while each window
  /// reports its own maxima (a maximum cannot be subtracted). Not cleared by a
  /// disarm, so the numbers survive to be read after the fact.
  final CallbackWindowStats armed;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CallbackTelemetry &&
          runtimeType == other.runtimeType &&
          budgetUs == other.budgetUs &&
          session == other.session &&
          armed == other.armed;

  @override
  int get hashCode => Object.hash(budgetUs, session, armed);

  @override
  String toString() =>
      'CallbackTelemetry(budget: ${budgetUs}us, session: $session, '
      'armed: $armed)';
}

/// One effects worker's telemetry (#1515): how quickly it woke for the
/// rounds it was woken for, and the jobs it ran.
@immutable
class FxWorkerStats {
  /// Creates an [FxWorkerStats].
  const new({
    this.wakes = 0,
    this.wakeMeanNs = 0,
    this.wakeMaxNs = 0,
    this.wakeBuckets = const [],
    this.jobs = 0,
    this.jobMeanNs = 0,
    this.jobMaxNs = 0,
    this.jobTotalNs = 0,
  });

  /// Projects a native `le_fx_worker_snapshot`.
  factory fromNative(le_fx_worker_snapshot native) => FxWorkerStats(
    wakes: native.wakes,
    wakeMeanNs: native.wake_mean_ns,
    wakeMaxNs: native.wake_max_ns,
    wakeBuckets: [
      for (var i = 0; i < LE_FX_WAKE_BUCKETS; i++) native.wake_buckets[i],
    ],
    jobs: native.jobs,
    jobMeanNs: native.job_mean_ns,
    jobMaxNs: native.job_max_ns,
    jobTotalNs: native.job_total_ns,
  );

  /// The rounds this worker woke for.
  final int wakes;

  /// How long after the callback's wake it was running: mean and worst, in
  /// nanoseconds.
  final int wakeMeanNs;

  /// See [wakeMeanNs].
  final int wakeMaxNs;

  /// The wake latencies, `LE_FX_WAKE_BUCKET_NS` (2 us) a bucket; the last also
  /// holds everything later.
  final List<int> wakeBuckets;

  /// The jobs it ran.
  final int jobs;

  /// How long a job took: mean and worst, in nanoseconds.
  final int jobMeanNs;

  /// See [jobMeanNs].
  final int jobMaxNs;

  /// Every job's time summed, in nanoseconds.
  final int jobTotalNs;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FxWorkerStats &&
          wakes == other.wakes &&
          wakeMeanNs == other.wakeMeanNs &&
          wakeMaxNs == other.wakeMaxNs &&
          _listEquals(wakeBuckets, other.wakeBuckets) &&
          jobs == other.jobs &&
          jobMeanNs == other.jobMeanNs &&
          jobMaxNs == other.jobMaxNs &&
          jobTotalNs == other.jobTotalNs;

  @override
  int get hashCode => Object.hash(
    wakes,
    wakeMeanNs,
    wakeMaxNs,
    Object.hashAll(wakeBuckets),
    jobs,
    jobMeanNs,
    jobMaxNs,
    jobTotalNs,
  );
}

/// The effects workers' telemetry (#1515): how many run, and how the
/// rounds they share with the audio callback went. A diagnostic pull, like
/// [CallbackTelemetry].
@immutable
class FxWorkersTelemetry {
  /// Creates an [FxWorkersTelemetry].
  const new({
    this.requested = 0,
    this.running = 0,
    this.rounds = 0,
    this.callbackJobs = 0,
    this.joinWaits = 0,
    this.joinWaitMeanNs = 0,
    this.joinWaitMaxNs = 0,
    this.workers = const [],
  });

  /// Projects a native `le_fx_workers_telemetry`.
  factory fromNative(le_fx_workers_telemetry native) => FxWorkersTelemetry(
    requested: native.requested,
    running: native.running,
    rounds: native.rounds,
    callbackJobs: native.callback_jobs,
    joinWaits: native.join_waits,
    joinWaitMeanNs: native.join_wait_mean_ns,
    joinWaitMaxNs: native.join_wait_max_ns,
    workers: [
      for (var i = 0; i < LE_FX_WORKERS_MAX; i++)
        FxWorkerStats.fromNative(native.worker[i]),
    ],
  );

  /// No workers: the desktop, and every engine that was not asked for any.
  static const FxWorkersTelemetry empty = FxWorkersTelemetry();

  /// The workers asked for.
  final int requested;

  /// The workers running: fewer than [requested] when the kernel refused one
  /// its core or its real-time priority, and 0 before the engine runs. What
  /// the effects admission counts.
  final int running;

  /// Rounds released to the workers, and the jobs the callback ran itself in
  /// them.
  final int rounds;

  /// See [rounds].
  final int callbackJobs;

  /// Rounds whose join waited for a job a worker had started, and how long:
  /// mean and worst, in nanoseconds.
  final int joinWaits;

  /// See [joinWaits].
  final int joinWaitMeanNs;

  /// See [joinWaits].
  final int joinWaitMaxNs;

  /// Each worker slot's own figures, `LE_FX_WORKERS_MAX` of them.
  final List<FxWorkerStats> workers;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FxWorkersTelemetry &&
          requested == other.requested &&
          running == other.running &&
          rounds == other.rounds &&
          callbackJobs == other.callbackJobs &&
          joinWaits == other.joinWaits &&
          joinWaitMeanNs == other.joinWaitMeanNs &&
          joinWaitMaxNs == other.joinWaitMaxNs &&
          _listEquals(workers, other.workers);

  @override
  int get hashCode => Object.hash(
    requested,
    running,
    rounds,
    callbackJobs,
    joinWaits,
    joinWaitMeanNs,
    joinWaitMaxNs,
    Object.hashAll(workers),
  );

  @override
  String toString() =>
      'FxWorkersTelemetry(running: $running of $requested, rounds: $rounds, '
      'join waits: $joinWaits, worst join: ${joinWaitMaxNs}ns)';
}

/// An immutable, lock-free snapshot of the native audio engine's state.
///
/// Published by the engine's audio thread and read by Dart on a render-rate
/// timer. The pure-Dart projection of the native `le_snapshot` struct — with
/// one deliberate omission: the audio-callback telemetry block, which is pulled
/// separately through `AudioEngine.callbackTelemetry()` so it never rides this
/// object's render-rate equality. See [CallbackTelemetry].
@immutable
class EngineSnapshot {
  /// Creates an [EngineSnapshot] with explicit values.
  const new({
    required this.isRunning,
    required this.sampleRate,
    required this.bufferFrames,
    required this.framesProcessed,
    required this.xrunCount,
    required this.inputRms,
    required this.inputPeak,
    required this.outputRms,
    required this.latencyState,
    required this.measuredLatencyMs,
    this.outputPeak = 0,
    this.devicePresent = false,
    this.inputChannels = 0,
    this.outputChannels = 0,
    this.excludedInputMask = 0,
    this.inputClipMask = 0,
    this.masterLengthFrames = 0,
    this.masterPositionFrames = 0,
    this.recordOffsetFrames = 0,
    this.fxAddedLatencyFrames = 0,
    this.masterGain = 1,
    this.tunerHz = 0,
    this.tunerConfidence = 0,
    this.tunerInput = -1,
    this.tunerMuteMask = 0,
    this.latencyRequest = 0,
    this.outputEnabledMask = 0xFFFFFFFF,
    this.isPerfArmed = false,
    this.isPerfSaving = false,
    this.perfFrames = 0,
    this.perfOverruns = 0,
    this.perfZeroFilledFrames = 0,
    this.perfStopped = false,
    this.perfRingSeconds = 0,
    this.perfStopReason = PerfStopReason.none,
    this.perfOvers = 0,
    this.perfCaptureStreams = 0,
    this.perfCaptureFrameBytes = 0,
    this.perfFailedCheckpoints = 0,
    this.tempoBpm = 0,
    this.tempoSource = TempoSource.none,
    this.tsNum = 4,
    this.tsDen = 4,
    this.syncTempo = true,
    this.quantizeDiv = GridDivision.off,
    this.loopBars = 0,
    this.tempoSettling = false,
    this.tempoEstimateBpm = 0,
    this.tempoConfidence = 0,
    this.tempoEstimateTrack = -1,
    this.loopBeats = 0,
    this.currentBeat = 0,
    this.clickMode = ClickMode.off,
    this.clickModeRevision = 0,
    this.recordStartRevision = 0,
    this.clickModeResult = 0,
    this.recordStartResult = 0,
    this.clickMask = 0,
    this.clickVolume = 1,
    this.countInBars = 0,
    this.countingIn = false,
    this.countInBeatsLeft = 0,
    this.looperMode = LooperMode.multi,
    this.primaryTrack = -1,
    this.rhythmMask = 1,
    this.tapTempoRefusals = 0,
    this.speed = SpeedFactor.normal,
    this.transposeBypass = false,
    this.recordedTempoBpm = 0,
    this.recordedLengthFrames = 0,
    this.songQueuedTrack = -1,
    this.songQueueProgress = 0,
    this.songLastSection = -1,
    this.songQueueRecord = false,
    this.fxDraining = FxDraining.none,
    this.followTempo = false,
    this.tempoFollow = TempoFollowState.free,
    this.pitchMode = PitchMode.unchanged,
    this.loopQuantize = LoopQuantize.off,
    this.loopQuantizeBypass = false,
    this.quantize = false,
    this.recordTimingRevision = 0,
    this.recordTimingResult = 0,
    this.autoRecord = false,
    this.overdubFeedback = 1,
    this.mixRevision = 0,
    this.inputPeaks = const [],
    this.monitorPeaks = const [],
    this.outputPeaks = const [],
    this.outputBusCount = 0,
    this.outputLevels = const [],
    this.outputMuted = const [],
    this.outputMono = const [],
    this.outputBalances = const [],
    this.outputFaultCounts = const [],
    this.tailResetRev = 0,
    this.perfFollowOutput = false,
    this.perfCaptureBus = -1,
    this.perfOutputLevel = 1,
    this.perfOutputMuted = false,
    this.perfCaptureMask = 0,
    this.perfOutputEnabledMask = 0,
    this.tracks = const [],
    this.instruments = InstrumentsSnapshot.initial,
    this.midiInput = MidiInputSnapshot.initial,
    this.clockSync = ClockSyncSnapshot.initial,
  });

  /// The snapshot of an engine that has never started.
  const new initial()
    : isRunning = false,
      devicePresent = false,
      sampleRate = 0,
      bufferFrames = 0,
      inputChannels = 0,
      outputChannels = 0,
      excludedInputMask = 0,
      inputClipMask = 0,
      framesProcessed = 0,
      xrunCount = 0,
      inputRms = 0,
      tunerHz = 0,
      tunerConfidence = 0,
      tunerInput = -1,
      tunerMuteMask = 0,
      inputPeak = 0,
      outputRms = 0,
      outputPeak = 0,
      latencyState = LatencyState.idle,
      measuredLatencyMs = -1,
      masterLengthFrames = 0,
      masterPositionFrames = 0,
      recordOffsetFrames = 0,
      fxAddedLatencyFrames = 0,
      masterGain = 1,
      latencyRequest = 0,
      outputEnabledMask = 0xFFFFFFFF,
      isPerfArmed = false,
      isPerfSaving = false,
      perfFrames = 0,
      perfOverruns = 0,
      perfZeroFilledFrames = 0,
      perfStopped = false,
      perfRingSeconds = 0,
      perfStopReason = PerfStopReason.none,
      perfOvers = 0,
      perfCaptureStreams = 0,
      perfCaptureFrameBytes = 0,
      perfFailedCheckpoints = 0,
      tempoBpm = 0,
      tempoSource = TempoSource.none,
      tsNum = 4,
      tsDen = 4,
      syncTempo = true,
      quantizeDiv = GridDivision.off,
      loopBars = 0,
      tempoSettling = false,
      tempoEstimateBpm = 0,
      tempoConfidence = 0,
      tempoEstimateTrack = -1,
      loopBeats = 0,
      currentBeat = 0,
      clickMode = ClickMode.off,
      clickModeRevision = 0,
      recordStartRevision = 0,
      clickModeResult = 0,
      recordStartResult = 0,
      clickMask = 0,
      clickVolume = 1,
      countInBars = 0,
      countingIn = false,
      countInBeatsLeft = 0,
      looperMode = LooperMode.multi,
      primaryTrack = -1,
      rhythmMask = 1,
      tapTempoRefusals = 0,
      speed = SpeedFactor.normal,
      transposeBypass = false,
      recordedTempoBpm = 0,
      recordedLengthFrames = 0,
      songQueuedTrack = -1,
      songQueueProgress = 0,
      songLastSection = -1,
      songQueueRecord = false,
      fxDraining = FxDraining.none,
      followTempo = false,
      tempoFollow = TempoFollowState.free,
      pitchMode = PitchMode.unchanged,
      loopQuantize = LoopQuantize.off,
      loopQuantizeBypass = false,
      quantize = false,
      recordTimingRevision = 0,
      recordTimingResult = 0,
      autoRecord = false,
      overdubFeedback = 1,
      mixRevision = 0,
      inputPeaks = const [],
      monitorPeaks = const [],
      outputPeaks = const [],
      outputBusCount = 0,
      outputLevels = const [],
      outputMuted = const [],
      outputMono = const [],
      outputBalances = const [],
      outputFaultCounts = const [],
      tailResetRev = 0,
      perfFollowOutput = false,
      perfCaptureBus = -1,
      perfOutputLevel = 1,
      perfOutputMuted = false,
      perfCaptureMask = 0,
      perfOutputEnabledMask = 0,
      tracks = const [],
      instruments = InstrumentsSnapshot.initial,
      midiInput = MidiInputSnapshot.initial,
      clockSync = ClockSyncSnapshot.initial;

  /// Projects a native `le_snapshot` struct (scalars) plus the already-read
  /// [tracks] into an [EngineSnapshot].
  ///
  /// Tracks are read separately (via `le_engine_get_track`) because this ffi
  /// version cannot index a native struct array.
  ///
  /// The per-channel meter lists are sized to the negotiated channel counts
  /// (clamped to the native `LE_MAX_CHANNELS` arrays), not to the arrays:
  /// this runs at render rate, and the entries past the device would only
  /// be zeros that every `==` and `hashCode` then walks.
  factory fromNative(le_snapshot native, List<TrackSnapshot> tracks) {
    final inputs = native.input_channels.clamp(0, LE_MAX_CHANNELS);
    final outputs = native.output_channels.clamp(0, LE_MAX_CHANNELS);
    final buses = native.output_bus_count.clamp(0, LE_MAX_OUTPUT_BUSES);
    return EngineSnapshot(
      isRunning: native.running != 0,
      devicePresent: native.device_present != 0,
      sampleRate: native.sample_rate,
      bufferFrames: native.buffer_frames,
      inputChannels: native.input_channels,
      outputChannels: native.output_channels,
      excludedInputMask: native.excluded_input_mask,
      inputClipMask: native.input_clip_mask,
      framesProcessed: native.frames_processed,
      xrunCount: native.xrun_count,
      inputRms: native.input_rms,
      tunerHz: native.tuner_hz,
      tunerConfidence: native.tuner_confidence,
      tunerInput: native.tuner_input,
      tunerMuteMask: native.tuner_mute_mask,
      inputPeak: native.input_peak,
      outputRms: native.output_rms,
      outputPeak: native.output_peak,
      latencyState: LatencyState.fromCode(native.latency_state),
      measuredLatencyMs: native.measured_latency_ms,
      masterLengthFrames: native.master_length_frames,
      masterPositionFrames: native.master_position_frames,
      recordOffsetFrames: native.record_offset_frames,
      fxAddedLatencyFrames: native.fx_added_latency_frames,
      masterGain: native.master_gain,
      latencyRequest: native.latency_request,
      outputEnabledMask: native.output_enabled_mask,
      isPerfArmed: native.perf_armed != 0,
      isPerfSaving: native.perf_saving != 0,
      perfFrames: native.perf_frames,
      perfOverruns: native.perf_overruns,
      perfZeroFilledFrames: native.perf_zero_filled_frames,
      perfStopped: native.perf_stopped != 0,
      perfRingSeconds: native.perf_ring_seconds,
      perfStopReason: PerfStopReason.fromNative(native.perf_stop_reason),
      perfOvers: native.perf_overs,
      perfCaptureStreams: native.perf_capture_streams,
      perfCaptureFrameBytes: native.perf_capture_frame_bytes,
      perfFailedCheckpoints: native.perf_checkpoint_failures,
      tempoBpm: native.tempo_bpm,
      tempoSource: TempoSource.fromCode(native.tempo_source),
      tsNum: native.ts_num,
      tsDen: native.ts_den,
      syncTempo: native.sync_tempo != 0,
      quantizeDiv: GridDivision.fromCode(native.quantize_div),
      loopBars: native.loop_bars,
      tempoSettling: native.tempo_settling != 0,
      tempoEstimateBpm: native.tempo_estimate_bpm,
      tempoConfidence: native.tempo_estimate_confidence,
      tempoEstimateTrack: native.tempo_estimate_track,
      loopBeats: native.loop_beats,
      currentBeat: native.current_beat,
      clickMode: ClickMode.fromCode(native.click_mode),
      clickModeRevision: native.click_mode_revision,
      recordStartRevision: native.record_start_revision,
      clickModeResult: native.click_mode_result,
      recordStartResult: native.record_start_result,
      clickMask: native.click_mask,
      clickVolume: native.click_volume,
      countInBars: native.count_in_bars,
      countingIn: native.counting_in != 0,
      countInBeatsLeft: native.count_in_beats_left,
      looperMode: LooperMode.fromCode(native.looper_mode),
      primaryTrack: native.primary_track,
      rhythmMask: native.rhythm_mask,
      tapTempoRefusals: native.tap_tempo_refusals,
      speed: SpeedFactor.fromRatio(native.speed_numer, native.speed_denom),
      transposeBypass: native.transpose_bypass != 0,
      recordedTempoBpm: native.recorded_tempo_bpm,
      recordedLengthFrames: native.recorded_length_frames,
      songQueuedTrack: native.song_queued_track,
      songQueueProgress: native.song_queue_progress,
      songLastSection: native.song_last_section,
      songQueueRecord: native.song_queue_record != 0,
      fxDraining: _fxDrainingOf(native),
      followTempo: native.follow_tempo != 0,
      tempoFollow: TempoFollowState.fromCode(native.tempo_follow),
      pitchMode: PitchMode.fromCode(native.pitch_follows_speed),
      loopQuantize: LoopQuantize(
        LoopQuantizeNote.fromCode(native.loop_quantize),
        amount: native.loop_quantize_amount,
      ),
      loopQuantizeBypass: native.loop_quantize_bypass != 0,
      quantize: native.quantize != 0,
      recordTimingRevision: native.record_timing_revision,
      recordTimingResult: native.record_timing_result,
      autoRecord: native.auto_record != 0,
      overdubFeedback: native.overdub_feedback,
      mixRevision: native.mix_revision,
      inputPeaks: [for (var i = 0; i < inputs; i++) native.input_peaks[i]],
      monitorPeaks: [for (var i = 0; i < inputs; i++) native.monitor_peaks[i]],
      outputPeaks: [for (var i = 0; i < outputs; i++) native.output_peaks[i]],
      outputBusCount: buses,
      outputLevels: [for (var k = 0; k < buses; k++) native.output_level[k]],
      outputMuted: [
        for (var k = 0; k < buses; k++) native.output_muted[k] != 0,
      ],
      outputMono: [for (var k = 0; k < buses; k++) native.output_mono[k] != 0],
      outputBalances: [
        for (var k = 0; k < buses; k++) native.output_balance[k],
      ],
      outputFaultCounts: [
        for (var k = 0; k < buses; k++) native.output_fault_count[k],
      ],
      tailResetRev: native.tail_reset_rev,
      perfFollowOutput: native.perf_follow_output != 0,
      perfCaptureBus: native.perf_capture_bus,
      perfOutputLevel: native.perf_output_level,
      perfOutputMuted: native.perf_output_muted != 0,
      perfCaptureMask: native.perf_capture_mask,
      perfOutputEnabledMask: native.perf_output_enabled_mask,
      tracks: tracks,
      instruments: InstrumentsSnapshot.fromNative(native),
      midiInput: MidiInputSnapshot.fromNative(native),
      clockSync: ClockSyncSnapshot.fromNative(native),
    );
  }

  /// This snapshot with the named facts replaced. Enumerated from the field
  /// list, so a decorator (the pumped test engine, which presents a
  /// configured-but-undriven engine as running) carries every other fact
  /// through instead of silently dropping the ones it forgot to copy.
  EngineSnapshot copyWith({
    bool? isRunning,
    bool? devicePresent,
    int? sampleRate,
    int? bufferFrames,
    int? inputChannels,
    int? outputChannels,
    int? excludedInputMask,
    int? inputClipMask,
    int? framesProcessed,
    int? xrunCount,
    double? tunerHz,
    double? tunerConfidence,
    int? tunerInput,
    int? tunerMuteMask,
    double? inputRms,
    double? inputPeak,
    double? outputRms,
    double? outputPeak,
    LatencyState? latencyState,
    double? measuredLatencyMs,
    int? masterLengthFrames,
    int? masterPositionFrames,
    int? recordOffsetFrames,
    int? fxAddedLatencyFrames,
    double? masterGain,
    int? latencyRequest,
    int? outputEnabledMask,
    bool? isPerfArmed,
    bool? isPerfSaving,
    int? perfFrames,
    int? perfOverruns,
    int? perfZeroFilledFrames,
    bool? perfStopped,
    int? perfRingSeconds,
    PerfStopReason? perfStopReason,
    int? perfOvers,
    int? perfCaptureStreams,
    int? perfCaptureFrameBytes,
    int? perfFailedCheckpoints,
    double? tempoBpm,
    TempoSource? tempoSource,
    int? tsNum,
    int? tsDen,
    bool? syncTempo,
    GridDivision? quantizeDiv,
    int? loopBars,
    bool? tempoSettling,
    double? tempoEstimateBpm,
    double? tempoConfidence,
    int? tempoEstimateTrack,
    int? loopBeats,
    int? currentBeat,
    ClickMode? clickMode,
    int? clickModeRevision,
    int? recordStartRevision,
    int? clickModeResult,
    int? recordStartResult,
    int? clickMask,
    double? clickVolume,
    int? countInBars,
    bool? countingIn,
    int? countInBeatsLeft,
    LooperMode? looperMode,
    int? primaryTrack,
    int? rhythmMask,
    int? tapTempoRefusals,
    SpeedFactor? speed,
    bool? transposeBypass,
    double? recordedTempoBpm,
    int? recordedLengthFrames,
    int? songQueuedTrack,
    double? songQueueProgress,
    int? songLastSection,
    bool? songQueueRecord,
    FxDraining? fxDraining,
    bool? followTempo,
    TempoFollowState? tempoFollow,
    PitchMode? pitchMode,
    LoopQuantize? loopQuantize,
    bool? loopQuantizeBypass,
    bool? quantize,
    int? recordTimingRevision,
    int? recordTimingResult,
    bool? autoRecord,
    double? overdubFeedback,
    int? mixRevision,
    List<double>? inputPeaks,
    List<double>? monitorPeaks,
    List<double>? outputPeaks,
    int? outputBusCount,
    List<double>? outputLevels,
    List<bool>? outputMuted,
    List<bool>? outputMono,
    List<double>? outputBalances,
    List<int>? outputFaultCounts,
    int? tailResetRev,
    bool? perfFollowOutput,
    int? perfCaptureBus,
    double? perfOutputLevel,
    bool? perfOutputMuted,
    int? perfCaptureMask,
    int? perfOutputEnabledMask,
    List<TrackSnapshot>? tracks,
    InstrumentsSnapshot? instruments,
    MidiInputSnapshot? midiInput,
    ClockSyncSnapshot? clockSync,
  }) => EngineSnapshot(
    isRunning: isRunning ?? this.isRunning,
    devicePresent: devicePresent ?? this.devicePresent,
    sampleRate: sampleRate ?? this.sampleRate,
    bufferFrames: bufferFrames ?? this.bufferFrames,
    inputChannels: inputChannels ?? this.inputChannels,
    outputChannels: outputChannels ?? this.outputChannels,
    excludedInputMask: excludedInputMask ?? this.excludedInputMask,
    inputClipMask: inputClipMask ?? this.inputClipMask,
    framesProcessed: framesProcessed ?? this.framesProcessed,
    xrunCount: xrunCount ?? this.xrunCount,
    tunerHz: tunerHz ?? this.tunerHz,
    tunerConfidence: tunerConfidence ?? this.tunerConfidence,
    tunerInput: tunerInput ?? this.tunerInput,
    tunerMuteMask: tunerMuteMask ?? this.tunerMuteMask,
    inputRms: inputRms ?? this.inputRms,
    inputPeak: inputPeak ?? this.inputPeak,
    outputRms: outputRms ?? this.outputRms,
    outputPeak: outputPeak ?? this.outputPeak,
    latencyState: latencyState ?? this.latencyState,
    measuredLatencyMs: measuredLatencyMs ?? this.measuredLatencyMs,
    masterLengthFrames: masterLengthFrames ?? this.masterLengthFrames,
    masterPositionFrames: masterPositionFrames ?? this.masterPositionFrames,
    recordOffsetFrames: recordOffsetFrames ?? this.recordOffsetFrames,
    fxAddedLatencyFrames: fxAddedLatencyFrames ?? this.fxAddedLatencyFrames,
    masterGain: masterGain ?? this.masterGain,
    latencyRequest: latencyRequest ?? this.latencyRequest,
    outputEnabledMask: outputEnabledMask ?? this.outputEnabledMask,
    isPerfArmed: isPerfArmed ?? this.isPerfArmed,
    isPerfSaving: isPerfSaving ?? this.isPerfSaving,
    perfFrames: perfFrames ?? this.perfFrames,
    perfOverruns: perfOverruns ?? this.perfOverruns,
    perfZeroFilledFrames: perfZeroFilledFrames ?? this.perfZeroFilledFrames,
    perfStopped: perfStopped ?? this.perfStopped,
    perfRingSeconds: perfRingSeconds ?? this.perfRingSeconds,
    perfStopReason: perfStopReason ?? this.perfStopReason,
    perfOvers: perfOvers ?? this.perfOvers,
    perfCaptureStreams: perfCaptureStreams ?? this.perfCaptureStreams,
    perfCaptureFrameBytes: perfCaptureFrameBytes ?? this.perfCaptureFrameBytes,
    perfFailedCheckpoints: perfFailedCheckpoints ?? this.perfFailedCheckpoints,
    tempoBpm: tempoBpm ?? this.tempoBpm,
    tempoSource: tempoSource ?? this.tempoSource,
    tsNum: tsNum ?? this.tsNum,
    tsDen: tsDen ?? this.tsDen,
    syncTempo: syncTempo ?? this.syncTempo,
    quantizeDiv: quantizeDiv ?? this.quantizeDiv,
    loopBars: loopBars ?? this.loopBars,
    tempoSettling: tempoSettling ?? this.tempoSettling,
    tempoEstimateBpm: tempoEstimateBpm ?? this.tempoEstimateBpm,
    tempoConfidence: tempoConfidence ?? this.tempoConfidence,
    tempoEstimateTrack: tempoEstimateTrack ?? this.tempoEstimateTrack,
    loopBeats: loopBeats ?? this.loopBeats,
    currentBeat: currentBeat ?? this.currentBeat,
    clickMode: clickMode ?? this.clickMode,
    clickModeRevision: clickModeRevision ?? this.clickModeRevision,
    recordStartRevision: recordStartRevision ?? this.recordStartRevision,
    clickModeResult: clickModeResult ?? this.clickModeResult,
    recordStartResult: recordStartResult ?? this.recordStartResult,
    clickMask: clickMask ?? this.clickMask,
    clickVolume: clickVolume ?? this.clickVolume,
    countInBars: countInBars ?? this.countInBars,
    countingIn: countingIn ?? this.countingIn,
    countInBeatsLeft: countInBeatsLeft ?? this.countInBeatsLeft,
    looperMode: looperMode ?? this.looperMode,
    primaryTrack: primaryTrack ?? this.primaryTrack,
    rhythmMask: rhythmMask ?? this.rhythmMask,
    tapTempoRefusals: tapTempoRefusals ?? this.tapTempoRefusals,
    speed: speed ?? this.speed,
    transposeBypass: transposeBypass ?? this.transposeBypass,
    recordedTempoBpm: recordedTempoBpm ?? this.recordedTempoBpm,
    recordedLengthFrames: recordedLengthFrames ?? this.recordedLengthFrames,
    songQueuedTrack: songQueuedTrack ?? this.songQueuedTrack,
    songQueueProgress: songQueueProgress ?? this.songQueueProgress,
    songLastSection: songLastSection ?? this.songLastSection,
    songQueueRecord: songQueueRecord ?? this.songQueueRecord,
    fxDraining: fxDraining ?? this.fxDraining,
    followTempo: followTempo ?? this.followTempo,
    tempoFollow: tempoFollow ?? this.tempoFollow,
    pitchMode: pitchMode ?? this.pitchMode,
    loopQuantize: loopQuantize ?? this.loopQuantize,
    loopQuantizeBypass: loopQuantizeBypass ?? this.loopQuantizeBypass,
    quantize: quantize ?? this.quantize,
    recordTimingRevision: recordTimingRevision ?? this.recordTimingRevision,
    recordTimingResult: recordTimingResult ?? this.recordTimingResult,
    autoRecord: autoRecord ?? this.autoRecord,
    overdubFeedback: overdubFeedback ?? this.overdubFeedback,
    mixRevision: mixRevision ?? this.mixRevision,
    inputPeaks: inputPeaks ?? this.inputPeaks,
    monitorPeaks: monitorPeaks ?? this.monitorPeaks,
    outputPeaks: outputPeaks ?? this.outputPeaks,
    outputBusCount: outputBusCount ?? this.outputBusCount,
    outputLevels: outputLevels ?? this.outputLevels,
    outputMuted: outputMuted ?? this.outputMuted,
    outputMono: outputMono ?? this.outputMono,
    outputBalances: outputBalances ?? this.outputBalances,
    outputFaultCounts: outputFaultCounts ?? this.outputFaultCounts,
    tailResetRev: tailResetRev ?? this.tailResetRev,
    perfFollowOutput: perfFollowOutput ?? this.perfFollowOutput,
    perfCaptureBus: perfCaptureBus ?? this.perfCaptureBus,
    perfOutputLevel: perfOutputLevel ?? this.perfOutputLevel,
    perfOutputMuted: perfOutputMuted ?? this.perfOutputMuted,
    perfCaptureMask: perfCaptureMask ?? this.perfCaptureMask,
    perfOutputEnabledMask: perfOutputEnabledMask ?? this.perfOutputEnabledMask,
    tracks: tracks ?? this.tracks,
    instruments: instruments ?? this.instruments,
    midiInput: midiInput ?? this.midiInput,
    clockSync: clockSync ?? this.clockSync,
  );

  /// Whether the audio device is open and the callback is running.
  final bool isRunning;

  /// Whether the pinned (or default) device is currently present.
  ///
  /// Distinct from [isRunning]: a device can be lost (e.g. unplugged) while the
  /// engine object still reports running until it is restarted. Flips to
  /// `false` on a device-lost / rerouted / interrupted notification.
  final bool devicePresent;

  /// Negotiated device sample rate in Hz.
  final int sampleRate;

  /// Negotiated device period (buffer) size in frames.
  final int bufferFrames;

  /// Negotiated hardware capture channel count.
  final int inputChannels;

  /// Negotiated hardware playback channel count.
  final int outputChannels;

  /// Bitmask of input channels excluded as loopback (never recorded, monitored,
  /// or routable). `0` when nothing is excluded (always so off macOS).
  final int excludedInputMask;

  /// HOT inputs: bit `c` set means a rail-run — `LE_CLIP_RUN` (4) consecutive
  /// raw samples at `|s| >= LE_CLIP_LEVEL` (0.999) — was seen on input `c`
  /// within the last `LE_CLIP_HOLD_MS` (1500 ms) of processed audio.
  ///
  /// Detected on the RAW device buffer, so the flag reflects the ADC.
  /// Loopback-excluded inputs never flag.
  final int inputClipMask;

  /// Total frames processed by the audio callback since the device started.
  final int framesProcessed;

  /// Device dropouts (xruns) since the device started, as reported by the
  /// backend: the ALSA path's recoveries and resyncs. CoreAudio exposes no
  /// xrun signal, so this stays `0` there. Monotonic; resets on each start.
  final int xrunCount;

  /// The chromatic tuner's detected fundamental in Hz, or `0` when the armed
  /// input carries no pitch this frame. Always `0` while [tunerInput] is `-1`.
  final double tunerHz;

  /// How periodic the analysed frame was, in `0..1`. Lets a reader hold the
  /// last good note through the gaps between picks rather than flickering.
  final double tunerConfidence;

  /// The hardware input the tuner is armed on, or `-1` when disarmed. Distinct
  /// from a zero [tunerHz]: armed-and-silent and not-armed need different
  /// words on screen.
  final int tunerInput;

  /// Inputs whose live monitors the tuner is silencing (bit `c` = input `c`),
  /// `0` whenever [tunerInput] is `-1` (#1229). Separate from, and ORed with,
  /// each monitor's own persistent mute.
  final int tunerMuteMask;

  /// Input RMS level for the most recent block, in `0..1`.
  final double inputRms;

  /// Input meter peak, in `0..1` (see [outputPeak]).
  final double inputPeak;

  /// Output RMS level for the most recent block, in `0..1`.
  final double outputRms;

  /// Master-bus absolute meter peak, in `0..1`, read after the master gain
  /// and limiter — what reaches the outputs. A sum can clip when no single
  /// track does, so the stage footer meters this.
  ///
  /// Every meter peak ([inputPeak], [outputPeak], [inputPeaks],
  /// [monitorPeaks], [outputPeaks], and a track's `peak`, `peakL` and
  /// `peakR`) is a peak meter (SEG-114): it takes a block's peak at once and
  /// otherwise falls 11.8 dB/s (20 dB in 1.7 s), reading `0` under
  /// -120 dBFS. A poll between blocks therefore sees the loudest recent
  /// peak, and a falling level moves smoothly. Lane peaks and instrument
  /// peaks stay the last block's.
  final double outputPeak;

  /// Phase of the latency harness.
  final LatencyState latencyState;

  /// Measured round-trip latency in milliseconds, valid only when
  /// [latencyState] is [LatencyState.done]; otherwise `-1` or stale.
  final double measuredLatencyMs;

  /// Master loop length in frames; `0` until the first recording is finalized.
  final int masterLengthFrames;

  /// Current master loop playhead in frames.
  final int masterPositionFrames;

  /// Record-offset latency compensation in frames (auto-set by a measurement).
  final int recordOffsetFrames;

  /// Added latency (frames) of the highest-latency audible or monitored lane
  /// chain: its engaged effects summed, the largest chain taken. The octaver
  /// family adds about 25 ms at 48 kHz, the oversampled Distortion under
  /// 0.1 ms (#1547), the Degrade 7 frames at 96 kHz; `0` when no such
  /// effect is engaged. Purely
  /// informational (see [fxAddedLatencyMs]); never feeds
  /// [recordOffsetFrames] or any compensation.
  final int fxAddedLatencyFrames;

  /// [fxAddedLatencyFrames] expressed in milliseconds at the current
  /// [sampleRate]; `0` when no effect adds latency or the rate is unknown.
  double get fxAddedLatencyMs =>
      sampleRate > 0 ? fxAddedLatencyFrames * 1000 / sampleRate : 0;

  /// Global master output gain in `0..1`, applied post-mix to the final output.
  /// Unity (`1.0`) by default and after every fresh start.
  final double masterGain;

  /// The request [latencyState] belongs to (`AudioEngine.measureLatencyPath`),
  /// so a caller waits for its own measurement and never reads a previous
  /// one's [LatencyState.done]. `0` before any request.
  final int latencyRequest;

  /// Structural output gate: bit c set => hardware output c is enabled (a
  /// routing target). A cleared bit removes it from the mix while its stored
  /// route masks are preserved (re-enabling restores them). All outputs are
  /// enabled by default; only bits in `[0, outputChannels)` are meaningful.
  /// (The domain-level `LooperState.isOutputEnabled` interprets this bit.)
  final int outputEnabledMask;

  /// Whether performance-recording capture is armed (`AudioEngine.perfArm` /
  /// `AudioEngine.perfDisarm`) — the RT taps are actively copying the master
  /// output (and each captured monitor input) into the capture rings.
  final bool isPerfArmed;

  /// Whether the take that `AudioEngine.perfDisarm` stopped is still being
  /// written: its audio is complete, and loop images are still to come.
  final bool isPerfSaving;

  /// Frames processed since the most recent `AudioEngine.perfArm`, regardless
  /// of any capture ring dropping frames. `0` when never armed.
  final int perfFrames;

  /// Capture frames dropped (a full ring) since the most recent
  /// `AudioEngine.perfArm`. `0` when never armed or nothing has overflowed.
  final int perfOverruns;

  /// Frames of digital silence the capture drain SUBSTITUTED into the take
  /// since the most recent `AudioEngine.perfArm`, summed over every file it
  /// writes.
  ///
  /// Broader than [perfOverruns], which only counts frames the audio thread
  /// could not enqueue: silence also gets written for audio that was counted
  /// but never tapped. Read it as zero vs non-zero — non-zero means the take
  /// contains silence the performer did not play, so the recorder latches it
  /// into the capture's glitch flag alongside [perfOverruns] (#710).
  final int perfZeroFilledFrames;

  /// Whether the capture drain thread stopped the take ITSELF: a write
  /// failed (disk full, a quota, a read-only remount, an I/O error), the
  /// destination reached its reserve, or a capture ring dropped a frame
  /// (#1198). [perfStopReason] says which.
  ///
  /// Distinct from a capture that is simply not armed: this says one WAS armed
  /// and ended. Without it the stop was invisible to the app — the capture
  /// stayed armed, its handles stayed open, and finalize never ran (#652).
  final bool perfStopped;

  /// Seconds each capture ring of the most recent take was granted, after
  /// the engine's ring memory cap (#1198); 0 before any arm.
  final int perfRingSeconds;

  /// Why the most recent take stopped; [PerfStopReason.none] while it runs.
  /// Survives the disarm, reset by the next arm.
  final PerfStopReason perfStopReason;

  /// Samples above full scale (magnitude over 1.0) across every stream of the
  /// take so far. Kept as recorded, never clipped (#1198).
  final int perfOvers;

  /// The streams the armed take captures, or the next arm would: the first
  /// enabled output pair, every monitored input as heard (#1198), and every
  /// input the device has and every instrument with a patch raw (#1805). 0
  /// when nothing could be captured.
  final int perfCaptureStreams;

  /// The bytes one frame of every [perfCaptureStreams] stream takes.
  final int perfCaptureFrameBytes;

  /// Checkpoints of the most recent take that could not be written: each
  /// leaves the other slot standing and the take running (#1198 D4).
  final int perfFailedCheckpoints;

  // ---- tempo grid (A1) ----

  /// Denominator-note beats per minute; `0` when [tempoSource] is
  /// [TempoSource.none] (no tempo ever set).
  final double tempoBpm;

  /// Where [tempoBpm] came from (D7 precedence).
  final TempoSource tempoSource;

  /// Time-signature numerator (default `4`).
  final int tsNum;

  /// Time-signature denominator, `4` or `8` (default `4`).
  final int tsDen;

  /// Whether loop↔grid sync is on (default `true`): finalizing the DEFINING
  /// loop establishes the loop↔grid relationship (bar count / tempo
  /// derivation — see `TempoControl.setSyncTempo`).
  final bool syncTempo;

  /// Musical quantization granularity (default [GridDivision.off]).
  final GridDivision quantizeDiv;

  /// Whole bars in the master loop, or `0` when no grid relationship exists
  /// (sync off, no loop, or the loop predates any grid) or the grid's beats
  /// do not make whole bars ([loopBeats]). The loop's audio length is never
  /// altered by the grid — this is a derived count.
  final int loopBars;

  /// Whether the beat analysis is still deciding a free first take's bar
  /// count (#1936): the tempo and bars may change until this reads false,
  /// at most a second after the take closes.
  final bool tempoSettling;

  /// While a free first take records, the analysis's live tempo estimate in
  /// BPM (#1936); `0` with none.
  final double tempoEstimateBpm;

  /// How sure the analysis is of [tempoEstimateBpm] (larger is surer); `0`
  /// with none.
  final double tempoConfidence;

  /// The track whose take [tempoEstimateBpm] is of (#1936), `-1` with none:
  /// another track recording at the same time has no estimate.
  final int tempoEstimateTrack;

  /// Whole beats (denominator notes) in the master loop, the grid's own
  /// count, or `0` with no grid (#1168). [loopBars] × [tsNum] for a
  /// whole-bar loop; a Divide of a sole 1- or 3-bar loop keeps the tempo and
  /// leaves 2 or 6 beats with [loopBars] `0`.
  final int loopBeats;

  /// Beat index (`0..tsNum-1`) within the bar: loop-driven, or driven by the
  /// count-in / free-running click; `0` when idle.
  final int currentBeat;

  // ---- click + count-in (A2) ----

  /// Click audibility mode (default [ClickMode.off]).
  final ClickMode clickMode;

  /// Callback completion revision; advances even for same-value refusals.
  ///
  /// Acquire `commandsSettled` before synchronously sampling this receipt;
  /// keep the sole mode writer reserved until the snapshot read completes.
  /// Resets on configure, while [clickMode] preserves its accepted value.
  final int clickModeRevision;

  /// Native result paired with [clickModeRevision]; prior mode on refusal.
  final int clickModeResult;

  /// Callback-completed recording-start pair revision; wraps as uint32.
  final int recordStartRevision;

  /// Native result paired with [recordStartRevision]; prior pair on refusal.
  final int recordStartResult;

  /// Bitmask of hardware output channels the click sounds on (bit c => out
  /// c). Default `0`: no outputs until explicitly routed.
  final int clickMask;

  /// Click volume in `0..LE_MAX_GAIN` (default `1`) — the click's only gain
  /// stage; master gain and the limiter never touch it.
  final double clickVolume;

  /// Count-in length in measures; `0` = off (default).
  final int countInBars;

  /// Whether a count-in is currently running.
  final bool countingIn;

  /// Beat countdown while counting in: the number of count-in beats still to
  /// come, INCLUSIVE of the one currently sounding (a one-bar 4/4 count-in
  /// reads 4, 3, 2, 1, then 0 as the recording starts). `0` when idle.
  final int countInBeatsLeft;

  // ---- looper mode (B2a) ----

  /// The five-mode axis (default [LooperMode.multi]). Locked (rejected,
  /// no-op) while any track has content (D4) — see [LooperMode]'s class doc.
  /// No semantics beyond the field exist yet for the non-multi values.
  final LooperMode looperMode;

  // ---- primary track (B3/B5c, D18) ----

  /// The crowned primary track's channel index, or `-1` when none has ever
  /// been crowned (default). Set by `LooperModeControl.crownPrimary`; only
  /// behaviorally meaningful in Sync/Band, but the designation itself
  /// persists across a clear/undo-to-empty and every mode switch (D18) —
  /// there is no "un-crown" call, so this only ever moves to another
  /// in-range channel, never back to `-1`, once first crowned.
  final int primaryTrack;

  /// Band's rhythm tracks, bit n for track n: they play together, and every
  /// other track is a section. Track 0 by default.
  final int rhythmMask;

  /// How many tapped tempos the audio thread refused because the loops that
  /// follow them would be longer than the longest loop; it only rises.
  final int tapTempoRefusals;

  /// The global Speed the callback applies to every recorded track (#1179).
  /// [SpeedFactor.normal] until a request lands.
  final SpeedFactor speed;

  /// Whether Transpose is bypassed globally (#1179): every track plays dry,
  /// its stored pitch kept ([TrackSnapshot.transpose]).
  final bool transposeBypass;

  /// The tempo the takes were recorded at (#1179 Audio & tempo follow), 0
  /// with no material.
  final double recordedTempoBpm;

  /// The master length [recordedTempoBpm] measured (#1179), 0 with none. A
  /// Session saves the pair so a recall commits the takes at the tempo they
  /// were laid down at and retimes from there.
  final int recordedLengthFrames;

  /// The Song or Band section waiting for the sounding section's end
  /// (#1077, #1323), or `-1` with none. Read from one native word together
  /// with [songQueueProgress] and [songQueueRecord], so they always describe
  /// the same request.
  final int songQueuedTrack;

  /// How much of that wait has played, `0`..`1`, measured by the audio
  /// engine; `0` with none, and while the sounding section still records its
  /// first take. It stays below `1` while the section waits: the handoff
  /// starts the section and clears the request in the same block.
  final double songQueueProgress;

  /// Whether the waiting request is a Record (#1323): a new take on an empty
  /// section, or an overdub on a stopped one (from its top in Song, in
  /// phase with the primary in Band). `false` for a Play, or with none.
  final bool songQueueRecord;

  /// The chain slots still running a tail after their switch went off
  /// (#1733), which the effects budget keeps charging until they drain.
  final FxDraining fxDraining;

  /// The Song section that sounded most recently (#1077), or `-1`. It
  /// survives a Stop and is forgotten when that track empties, on a mode
  /// switch and on configure; it is not saved with a session.
  final int songLastSection;

  /// The Follow tempo default every track inherits (#1179): with it, a
  /// song-tempo change retimes the recorded tracks.
  final bool followTempo;

  /// What a song-tempo change does now, and why not when it is locked.
  final TempoFollowState tempoFollow;

  /// The Pitch default every track inherits (#1179).
  final PitchMode pitchMode;

  /// The Quantize setting every track inherits (SEG-306).
  final LoopQuantize loopQuantize;

  /// Whether every track plays as recorded, its Quantize setting kept.
  final bool loopQuantizeBypass;

  /// The global loop-grid record quantize gate the engine holds (slice 2b):
  /// what a record press over a master waits for, together with
  /// [quantizeDiv]. Published so the effective record timing is read from
  /// the engine rather than from what was last sent.
  final bool quantize;

  /// Even callback publication sequence, wrapping modulo 32 bits.
  final int recordTimingRevision;

  /// Native result paired with [recordTimingRevision] and the complete tuple.
  final int recordTimingResult;

  /// Whether recording is sound-activated (slice 2b). Published because the
  /// engine clears it when a count-in is set, and clears the count-in when
  /// it is set: the two exclude each other at the engine boundary (D9).
  final bool autoRecord;

  /// The global overdub feedback coefficient in `0..1` (slice 2b): what an
  /// overdub pass keeps of the existing layer at the write head; `1` keeps
  /// it all (the classic additive overdub). Per-track overrides are on
  /// [TrackSnapshot.overdubFeedbackOverride].
  final double overdubFeedback;

  /// Per-input RAW device meter peak, `0..1` (see [outputPeak]), indexed
  /// by hardware channel: one entry per channel the device has (length
  /// [inputChannels]; empty while no device is open). Read before the
  /// trim, like [inputClipMask], so a hot ADC reads hot
  /// however the trim is set. A meter peak like [outputPeak].
  final List<double> inputPeaks;

  /// Last atomically applied mix edit. Zero after reconfigure.
  final int mixRevision;

  /// Per-input stereo peak before output folding, after chain, gain and pan.
  /// Peaks can exceed unity; `0` while
  /// the monitor is off or muted. Indexed like [inputPeaks].
  final List<double> monitorPeaks;

  /// Per-output level after the master gain and limiter over the most recent
  /// block, `0..1`, indexed by hardware output channel: one entry per channel
  /// the device has (length [outputChannels]; empty while no device is open).
  final List<double> outputPeaks;

  /// The number of output buses the open device has: one per stereo pair of
  /// [outputChannels] (an odd count leaves a single-channel last bus); `0`
  /// while no device is open. The four bus lists below have this length.
  final int outputBusCount;

  /// Per-bus level (`0..1`), retained behind a mute.
  final List<double> outputLevels;

  /// Per-bus mute.
  final List<bool> outputMuted;

  /// Per-bus Mono (the averaged mix on both jacks, balance ignored).
  final List<bool> outputMono;

  /// Per-bus balance (`-1..1`), retained while Mono.
  final List<double> outputBalances;

  /// Per-bus count of damaged signals (NaN or infinity) met since the engine
  /// was created: the bad samples played as silence (SEG-73). A fault that
  /// goes on counts at most ten times a second.
  final List<int> outputFaultCounts;

  /// Advances once per Cut all sound the audio thread applied: a change here
  /// is the only signal that every tail was cleared.
  final int tailResetRev;

  /// The capture policy of the armed performance take (`true` = Follow
  /// output volume), or the one the next arm would freeze while disarmed.
  final bool perfFollowOutput;

  /// The output destination the armed performance take captures (the first
  /// one with an enabled channel, frozen at arm), or the one the next arm
  /// would capture; `-1` when no output is enabled. The offline render
  /// replays this destination's level and mute under [perfFollowOutput].
  final int perfCaptureBus;

  /// Selected destination level at the actual arm boundary.
  final double perfOutputLevel;

  /// Selected destination mute at the actual arm boundary.
  final bool perfOutputMuted;

  /// Physical capture channels frozen at arm.
  final int perfCaptureMask;

  /// Structural output gate at the actual arm boundary.
  final int perfOutputEnabledMask;

  /// Per-track snapshots (length == active track count).
  final List<TrackSnapshot> tracks;

  /// The instrument slots: patches, voices, peaks and the synth epoch
  /// (#1197).
  final InstrumentsSnapshot instruments;

  /// The MIDI input ports: attached captures and running totals.
  final MidiInputSnapshot midiInput;

  /// The MIDI clock follower.
  final ClockSyncSnapshot clockSync;

  /// The number of tracks.
  int get trackCount => tracks.length;

  TrackSnapshot get _track0 =>
      tracks.isNotEmpty ? tracks.first : const TrackSnapshot.empty();

  /// Track 0 state (back-compat single-track accessor).
  TrackState get trackState => _track0.state;

  /// Track 0 volume (back-compat single-track accessor).
  double get trackVolume => _track0.volume;

  /// Track 0 mute (back-compat single-track accessor).
  bool get trackMuted => _track0.muted;

  /// Track 0 length (back-compat single-track accessor).
  int get trackLengthFrames => _track0.lengthFrames;

  /// Track 0 undo depth (back-compat single-track accessor).
  int get trackUndoDepth => _track0.undoDepth;

  /// Track 0 RMS (back-compat single-track accessor).
  double get trackRms => _track0.rms;

  /// Track 0 peak (back-compat single-track accessor).
  double get trackPeak => _track0.peak;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EngineSnapshot &&
          runtimeType == other.runtimeType &&
          isRunning == other.isRunning &&
          devicePresent == other.devicePresent &&
          sampleRate == other.sampleRate &&
          bufferFrames == other.bufferFrames &&
          inputChannels == other.inputChannels &&
          outputChannels == other.outputChannels &&
          excludedInputMask == other.excludedInputMask &&
          inputClipMask == other.inputClipMask &&
          framesProcessed == other.framesProcessed &&
          xrunCount == other.xrunCount &&
          tunerHz == other.tunerHz &&
          tunerConfidence == other.tunerConfidence &&
          tunerInput == other.tunerInput &&
          tunerMuteMask == other.tunerMuteMask &&
          inputRms == other.inputRms &&
          inputPeak == other.inputPeak &&
          outputRms == other.outputRms &&
          outputPeak == other.outputPeak &&
          latencyState == other.latencyState &&
          measuredLatencyMs == other.measuredLatencyMs &&
          masterLengthFrames == other.masterLengthFrames &&
          masterPositionFrames == other.masterPositionFrames &&
          recordOffsetFrames == other.recordOffsetFrames &&
          fxAddedLatencyFrames == other.fxAddedLatencyFrames &&
          masterGain == other.masterGain &&
          latencyRequest == other.latencyRequest &&
          outputEnabledMask == other.outputEnabledMask &&
          isPerfArmed == other.isPerfArmed &&
          isPerfSaving == other.isPerfSaving &&
          perfFrames == other.perfFrames &&
          perfOverruns == other.perfOverruns &&
          perfZeroFilledFrames == other.perfZeroFilledFrames &&
          perfStopped == other.perfStopped &&
          perfRingSeconds == other.perfRingSeconds &&
          perfStopReason == other.perfStopReason &&
          perfOvers == other.perfOvers &&
          perfCaptureStreams == other.perfCaptureStreams &&
          perfCaptureFrameBytes == other.perfCaptureFrameBytes &&
          perfFailedCheckpoints == other.perfFailedCheckpoints &&
          tempoBpm == other.tempoBpm &&
          tempoSource == other.tempoSource &&
          tsNum == other.tsNum &&
          tsDen == other.tsDen &&
          syncTempo == other.syncTempo &&
          quantizeDiv == other.quantizeDiv &&
          loopBars == other.loopBars &&
          tempoSettling == other.tempoSettling &&
          tempoEstimateBpm == other.tempoEstimateBpm &&
          tempoConfidence == other.tempoConfidence &&
          tempoEstimateTrack == other.tempoEstimateTrack &&
          loopBeats == other.loopBeats &&
          currentBeat == other.currentBeat &&
          clickMode == other.clickMode &&
          clickModeRevision == other.clickModeRevision &&
          recordStartRevision == other.recordStartRevision &&
          clickModeResult == other.clickModeResult &&
          recordStartResult == other.recordStartResult &&
          clickMask == other.clickMask &&
          clickVolume == other.clickVolume &&
          countInBars == other.countInBars &&
          countingIn == other.countingIn &&
          countInBeatsLeft == other.countInBeatsLeft &&
          looperMode == other.looperMode &&
          primaryTrack == other.primaryTrack &&
          rhythmMask == other.rhythmMask &&
          tapTempoRefusals == other.tapTempoRefusals &&
          speed == other.speed &&
          transposeBypass == other.transposeBypass &&
          recordedTempoBpm == other.recordedTempoBpm &&
          recordedLengthFrames == other.recordedLengthFrames &&
          songQueuedTrack == other.songQueuedTrack &&
          songQueueProgress == other.songQueueProgress &&
          songLastSection == other.songLastSection &&
          songQueueRecord == other.songQueueRecord &&
          fxDraining == other.fxDraining &&
          followTempo == other.followTempo &&
          tempoFollow == other.tempoFollow &&
          pitchMode == other.pitchMode &&
          loopQuantize == other.loopQuantize &&
          loopQuantizeBypass == other.loopQuantizeBypass &&
          quantize == other.quantize &&
          recordTimingRevision == other.recordTimingRevision &&
          recordTimingResult == other.recordTimingResult &&
          autoRecord == other.autoRecord &&
          overdubFeedback == other.overdubFeedback &&
          mixRevision == other.mixRevision &&
          _listEquals(inputPeaks, other.inputPeaks) &&
          _listEquals(monitorPeaks, other.monitorPeaks) &&
          _listEquals(outputPeaks, other.outputPeaks) &&
          outputBusCount == other.outputBusCount &&
          _listEquals(outputLevels, other.outputLevels) &&
          _listEquals(outputMuted, other.outputMuted) &&
          _listEquals(outputMono, other.outputMono) &&
          _listEquals(outputBalances, other.outputBalances) &&
          _listEquals(outputFaultCounts, other.outputFaultCounts) &&
          tailResetRev == other.tailResetRev &&
          perfFollowOutput == other.perfFollowOutput &&
          perfOutputLevel == other.perfOutputLevel &&
          perfOutputMuted == other.perfOutputMuted &&
          perfCaptureMask == other.perfCaptureMask &&
          perfOutputEnabledMask == other.perfOutputEnabledMask &&
          perfCaptureBus == other.perfCaptureBus &&
          _listEquals(tracks, other.tracks) &&
          instruments == other.instruments &&
          midiInput == other.midiInput &&
          clockSync == other.clockSync;

  @override
  int get hashCode => Object.hashAll([
    isRunning,
    devicePresent,
    sampleRate,
    bufferFrames,
    inputChannels,
    outputChannels,
    excludedInputMask,
    inputClipMask,
    framesProcessed,
    xrunCount,
    inputRms,
    tunerHz,
    tunerConfidence,
    tunerInput,
    tunerMuteMask,
    inputPeak,
    outputRms,
    outputPeak,
    latencyState,
    measuredLatencyMs,
    masterLengthFrames,
    masterPositionFrames,
    recordOffsetFrames,
    fxAddedLatencyFrames,
    masterGain,
    latencyRequest,
    outputEnabledMask,
    isPerfArmed,
    isPerfSaving,
    perfFrames,
    perfOverruns,
    perfZeroFilledFrames,
    perfStopped,
    perfRingSeconds,
    perfStopReason,
    perfOvers,
    perfCaptureStreams,
    perfCaptureFrameBytes,
    perfFailedCheckpoints,
    tempoBpm,
    tempoSource,
    tsNum,
    tsDen,
    syncTempo,
    quantizeDiv,
    loopBars,
    tempoSettling,
    tempoEstimateBpm,
    tempoConfidence,
    tempoEstimateTrack,
    loopBeats,
    currentBeat,
    clickMode,
    clickModeRevision,
    recordStartRevision,
    clickModeResult,
    recordStartResult,
    clickMask,
    clickVolume,
    countInBars,
    countingIn,
    countInBeatsLeft,
    looperMode,
    primaryTrack,
    rhythmMask,
    tapTempoRefusals,
    speed,
    transposeBypass,
    recordedTempoBpm,
    recordedLengthFrames,
    songQueuedTrack,
    songQueueProgress,
    songLastSection,
    songQueueRecord,
    fxDraining,
    followTempo,
    tempoFollow,
    pitchMode,
    loopQuantize,
    loopQuantizeBypass,
    quantize,
    recordTimingRevision,
    recordTimingResult,
    autoRecord,
    overdubFeedback,
    mixRevision,
    Object.hashAll(inputPeaks),
    Object.hashAll(monitorPeaks),
    Object.hashAll(outputPeaks),
    outputBusCount,
    Object.hashAll(outputLevels),
    Object.hashAll(outputMuted),
    Object.hashAll(outputMono),
    Object.hashAll(outputBalances),
    Object.hashAll(outputFaultCounts),
    tailResetRev,
    perfFollowOutput,
    perfCaptureBus,
    perfOutputLevel,
    perfOutputMuted,
    perfCaptureMask,
    perfOutputEnabledMask,
    instruments,
    midiInput,
    clockSync,
    ...tracks,
  ]);

  @override
  String toString() =>
      'EngineSnapshot(running: $isRunning, '
      'devicePresent: $devicePresent, '
      'sampleRate: $sampleRate, tracks: $trackCount, '
      'latencyRequest: $latencyRequest, '
      'master: $masterPositionFrames/$masterLengthFrames, '
      'latency: ${latencyState.name}/$measuredLatencyMs ms)';
}

/// The native snapshot's draining masks (#1733).
FxDraining _fxDrainingOf(le_snapshot native) {
  final masks = <(FxOwner, int, int), int>{};
  void add(FxOwner owner, int channel, int lane, int mask) {
    if (mask != 0) masks[(owner, channel, lane)] = mask;
  }

  for (var k = 0; k < LE_MAX_MONITORED_INPUTS; k++) {
    add(FxOwner.monitor, k, 0, native.fx_draining_monitor[k]);
  }
  for (var t = 0; t < LE_MAX_TRACKS; t++) {
    for (var l = 0; l < LE_MAX_LANES; l++) {
      add(FxOwner.lane, t, l, native.fx_draining_lane[t][l]);
    }
    add(FxOwner.track, t, 0, native.fx_draining_track[t]);
  }
  add(FxOwner.allTracks, 0, 0, native.fx_draining_all_tracks);
  for (var b = 0; b < LE_MAX_OUTPUT_BUSES; b++) {
    add(FxOwner.output, b, 0, native.fx_draining_output[b]);
  }
  return masks.isEmpty ? FxDraining.none : FxDraining(masks);
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
