import 'dart:ffi';

import 'package:meta/meta.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';

/// The engine's MIDI outputs, mirroring the native `LE_MAX_MIDI_OUTS`.
const int kMaxMidiOutputs = LE_MAX_MIDI_OUTS;

/// The furthest an output's clock is moved either way, in milliseconds
/// (`LE_CLOCK_OFFSET_MAX_MS`).
const int kMaxClockOffsetMs = LE_CLOCK_OFFSET_MAX_MS;

/// Where the clock follower is. Mirrors the native `le_clock_state`.
enum ClockState {
  /// Segno sets the tempo.
  internal,

  /// An external source is selected and no usable clock has arrived.
  waiting,

  /// The tempo follows the source.
  synced,

  /// The source's clock stopped arriving.
  lost;

  /// Maps a native `le_clock_state` integer. Unknown values map to
  /// [ClockState.internal].
  static ClockState fromCode(int code) => switch (code) {
    1 => ClockState.waiting,
    2 => ClockState.synced,
    3 => ClockState.lost,
    _ => ClockState.internal,
  };
}

/// What the loops do when the clock is lost. Mirrors the native
/// `le_clock_loss_policy`, in its order.
enum ClockLossPolicy {
  /// They play on at the last tempo.
  keepPlaying,

  /// They stop.
  stopLoops,
}

/// One complete clock setting, sent to the engine as a whole.
@immutable
class ClockSyncVector {
  /// Creates a [ClockSyncVector].
  const new({
    this.sourcePort,
    this.followTransport = false,
    this.lossPolicy = ClockLossPolicy.keepPlaying,
  });

  /// The MIDI input port that sets the tempo, or null for Segno's own.
  final int? sourcePort;

  /// Whether the source's Start, Stop and Continue play and stop the loops.
  final bool followTransport;

  /// What the loops do when the clock is lost.
  final ClockLossPolicy lossPolicy;

  @override
  bool operator ==(Object other) =>
      other is ClockSyncVector &&
      other.sourcePort == sourcePort &&
      other.followTransport == followTransport &&
      other.lossPolicy == lossPolicy;

  @override
  int get hashCode => Object.hash(sourcePort, followTransport, lossPolicy);
}

/// What one MIDI output is sent.
@immutable
class ClockOutputConfig {
  /// Creates a [ClockOutputConfig].
  const new({
    this.clock = false,
    this.playStop = false,
    this.offsetMs = 0,
    this.thru = false,
  });

  /// Whether it is sent the clock.
  final bool clock;

  /// Whether it is also sent Start and Stop. Nothing without [clock].
  final bool playStop;

  /// How much later (or earlier, below 0) Segno's own clock goes out.
  final int offsetMs;

  /// Whether it repeats what arrives at the input of the same serial port
  /// instead of sending a clock.
  final bool thru;

  @override
  bool operator ==(Object other) =>
      other is ClockOutputConfig &&
      other.clock == clock &&
      other.playStop == playStop &&
      other.offsetMs == offsetMs &&
      other.thru == thru;

  @override
  int get hashCode => Object.hash(clock, playStop, offsetMs, thru);
}

/// An open MIDI output the engine can send on: the native `le_midi_out`
/// handle its client owns. Valid until that client is disposed; closing the
/// client's port takes it off the engine first.
@immutable
class MidiOutputHandle {
  /// Wraps a native output handle.
  const new(this.pointer);

  /// The native `le_midi_out*`.
  final Pointer<le_midi_out> pointer;

  @override
  bool operator ==(Object other) =>
      other is MidiOutputHandle && other.pointer == pointer;

  @override
  int get hashCode => pointer.hashCode;
}

/// The clock follower, read from the snapshot. The pulse count is not
/// projected: it moves 48 times a second and would make every snapshot
/// unequal to the last.
@immutable
class ClockSyncSnapshot {
  /// Creates a [ClockSyncSnapshot].
  const new({
    this.state = ClockState.internal,
    this.applied = const ClockSyncVector(),
    this.bpm = 0,
    this.outOfRange = false,
    this.tempoHeld = false,
    this.losses = 0,
    this.cutFrames = 0,
    this.detaches = 0,
    this.songPositionsRefused = 0,
    this.receipt = 0,
    this.result = 0,
  });

  /// Projects the clock fields of a native snapshot.
  factory fromNative(le_snapshot native) => ClockSyncSnapshot(
    state: ClockState.fromCode(native.clock_state),
    applied: ClockSyncVector(
      sourcePort: native.clock_source_port < 0
          ? null
          : native.clock_source_port,
      followTransport: native.clock_follow_transport != 0,
      lossPolicy: native.clock_loss_policy == ClockLossPolicy.stopLoops.index
          ? ClockLossPolicy.stopLoops
          : ClockLossPolicy.keepPlaying,
    ),
    bpm: native.clock_bpm,
    outOfRange: native.clock_out_of_range != 0,
    tempoHeld: native.clock_tempo_held != 0,
    losses: native.clock_losses,
    cutFrames: native.clock_cut_frames,
    detaches: native.clock_detaches,
    songPositionsRefused: native.clock_spp_refused,
    receipt: native.clock_receipt,
    result: native.clock_result,
  );

  /// Segno's own clock, nothing asked for yet.
  static const ClockSyncSnapshot initial = ClockSyncSnapshot();

  /// Where the follower is.
  final ClockState state;

  /// The vector in force.
  final ClockSyncVector applied;

  /// The source's tempo for display, in denominator-note beats per minute;
  /// the last one while the clock is lost, 0 before the first.
  final double bpm;

  /// Whether a steady clock arrives at a tempo outside 30 to 300.
  final bool outOfRange;

  /// Whether the loops do not run at the source's tempo: they wait for a
  /// take, an arm or a count-in to end, or cannot be retimed.
  final bool tempoHeld;

  /// How many times the clock was lost.
  final int losses;

  /// The frames the last loss cut from the takes it ended; 0 when all of
  /// them were kept.
  final int cutFrames;

  /// How many times a tempo change left a track at its recorded speed since
  /// the source was selected.
  final int detaches;

  /// How many Song Positions were ignored since the source was selected.
  final int songPositionsRefused;

  /// The number of the last request answered (`ClockSync.setClockSync`).
  final int receipt;

  /// That request's native `le_result`.
  final int result;

  @override
  bool operator ==(Object other) =>
      other is ClockSyncSnapshot &&
      other.state == state &&
      other.applied == applied &&
      other.bpm == bpm &&
      other.outOfRange == outOfRange &&
      other.tempoHeld == tempoHeld &&
      other.losses == losses &&
      other.cutFrames == cutFrames &&
      other.detaches == detaches &&
      other.songPositionsRefused == songPositionsRefused &&
      other.receipt == receipt &&
      other.result == result;

  @override
  int get hashCode => Object.hash(
    state,
    applied,
    bpm,
    outOfRange,
    tempoHeld,
    losses,
    cutFrames,
    detaches,
    songPositionsRefused,
    receipt,
    result,
  );
}
