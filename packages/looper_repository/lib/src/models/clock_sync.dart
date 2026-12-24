import 'package:equatable/equatable.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

/// The MIDI outputs that can be sent clock, or repeat the DIN input, at once.
const int kMaxClockOutputs = engine.kMaxMidiOutputs;

/// The furthest an output's clock is moved either way, in milliseconds.
const int kMaxClockOffsetMs = engine.kMaxClockOffsetMs;

/// Where the MIDI clock follower is.
enum ClockState {
  /// Segno sets the tempo.
  internal,

  /// Another device is to set it, and no usable clock has arrived.
  waiting,

  /// The tempo follows the other device.
  synced,

  /// The other device's clock stopped arriving.
  lost,
}

/// What the loops do when the MIDI clock is lost.
enum ClockLossPolicy {
  /// They play on at the last tempo.
  keepPlaying,

  /// They stop.
  stopLoops,
}

/// Who sets the tempo, and what follows from it.
class ClockSettings extends Equatable {
  /// Creates [ClockSettings]; Segno's own clock by default.
  const new({
    this.sourcePort,
    this.followTransport = false,
    this.lossPolicy = ClockLossPolicy.keepPlaying,
  });

  /// The engine MIDI input port that sets the tempo, or null for Segno's own
  /// clock. Its device need not be connected.
  final int? sourcePort;

  /// Whether the other device's Start, Stop and Continue play and stop the
  /// loops.
  final bool followTransport;

  /// What the loops do when the clock is lost.
  final ClockLossPolicy lossPolicy;

  /// Whether another device sets the tempo.
  bool get isExternal => sourcePort != null;

  /// These settings with Segno's own clock.
  ClockSettings get internal =>
      ClockSettings(followTransport: followTransport, lossPolicy: lossPolicy);

  @override
  List<Object?> get props => [sourcePort, followTransport, lossPolicy];
}

/// What one MIDI output is sent.
class ClockOutput extends Equatable {
  /// Creates a [ClockOutput]; nothing by default.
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

  /// Whether it repeats what arrives at the DIN input instead of sending a
  /// clock. Only the DIN output does.
  final bool thru;

  @override
  List<Object?> get props => [clock, playStop, offsetMs, thru];
}

/// What the MIDI clock follower holds, as the engine reports it.
class ClockStatus extends Equatable {
  /// Creates a [ClockStatus]; Segno's own clock by default.
  const new({
    this.state = ClockState.internal,
    this.bpm = 0,
    this.outOfRange = false,
    this.tempoHeld = false,
    this.losses = 0,
    this.cutFrames = 0,
    this.detaches = 0,
    this.songPositionsRefused = 0,
  });

  /// Where the follower is.
  final ClockState state;

  /// The other device's tempo in denominator-note beats per minute; the last
  /// one while the clock is lost, 0 before the first.
  final double bpm;

  /// Whether a steady clock arrives at a tempo outside 30 to 300.
  final bool outOfRange;

  /// Whether the loops do not run at the other device's tempo: they wait for
  /// a take, an arm or a count-in to end, or cannot be retimed.
  final bool tempoHeld;

  /// How many times the clock was lost.
  final int losses;

  /// The frames the last loss cut from the takes it ended; 0 when it kept
  /// all of them.
  final int cutFrames;

  /// How many times a tempo change left a track at its recorded speed since
  /// the device was selected.
  final int detaches;

  /// How many Song Positions were ignored since the device was selected.
  final int songPositionsRefused;

  @override
  List<Object?> get props => [
    state,
    bpm,
    outOfRange,
    tempoHeld,
    losses,
    cutFrames,
    detaches,
    songPositionsRefused,
  ];
}
