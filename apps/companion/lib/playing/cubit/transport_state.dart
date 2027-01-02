part of 'transport_cubit.dart';

/// What the console plays, and what of it can be changed now.
class const TransportState({
  final TransportInfo? transport,
  final RigInfo? rig,

  /// Where the shared loop is, on this device's time. Null without one.
  final LoopAnchor? loop,

  /// Whether the console answers, or did a moment ago.
  final bool isThere = false,

  /// Whether there is a change to take back.
  final bool canUndo = false,
}) extends Equatable {
  /// The fewest and the most beats a minute that the console takes.
  static const double minTempo = 30;
  static const double maxTempo = 300;

  /// Whether the music plays, so that the button stops it.
  bool get isPlaying => transport?.playing ?? false;

  /// The tempo in whole beats a minute, or null when there is none.
  int? get tempo => switch (transport?.bpm.round()) {
    null || 0 => null,
    final bpm => bpm,
  };

  /// Whether the player can take the tempo away. The loops keep theirs.
  bool get canClearTempo =>
      isThere && tempo != null && tempoLock == null && !signatureLocked;

  /// The beats in a bar, and the note that a beat is.
  (int, int)? get signature => switch (transport) {
    TransportInfo(:final numerator, :final denominator) => (
      numerator,
      denominator,
    ),
    null => null,
  };

  /// Whether the loops hold the [signature].
  bool get signatureLocked => transport?.signatureLocked ?? false;

  /// Whether the loop can be read as half its bars, and as twice as many.
  bool get canHalve => isThere && (transport?.canHalve ?? false);
  bool get canDouble => isThere && (transport?.canDouble ?? false);

  /// The bars of the shared loop, when there are few enough to tell apart.
  int get bars => switch (transport?.loopBars) {
    final bars? when bars >= 1 && bars <= 16 => bars,
    _ => 1,
  };

  /// Why the button that starts and stops the music does nothing, or null when
  /// it works.
  PlayHindrance? get hindrance {
    final transport = this.transport;
    if (!isThere || transport == null) return PlayHindrance.off;
    if (transport.playing) {
      return transport.canStop ? null : PlayHindrance.recording;
    }
    if (transport.canPlay) return null;
    if (rig?.busy ?? false) return PlayHindrance.loading;
    return (rig?.running ?? true)
        ? PlayHindrance.nothing
        : PlayHindrance.noSound;
  }

  /// Who does not let the tempo change, or null when it can.
  TempoLock? get tempoLock => switch (transport) {
    TransportInfo(externalClock: true) => TempoLock.otherDevice,
    TransportInfo(tempoLocked: true) => TempoLock.loops,
    _ => null,
  };

  @override
  List<Object?> get props => [transport, rig, loop, isThere, canUndo];
}

/// Why the music can neither start nor stop now.
enum PlayHindrance {
  /// No console answers.
  off,

  /// The first loop is not finished: a Stop would change nothing.
  recording,

  /// A session is loading.
  loading,

  /// The audio does not run.
  noSound,

  /// Nothing is recorded.
  nothing,
}

/// What holds the tempo.
enum TempoLock { loops, otherDevice }
