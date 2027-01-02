part of 'state_value.dart';

/// What each loop mode needs of the loops, and what the tracks are in those
/// modes. The mode itself is `RigInfo.mode`.
final class LoopModesInfo extends StateValue {
  /// Creates a [LoopModesInfo].
  const new({
    required this.switches,
    required this.lengths,
    required this.sources,
    required this.rhythm,
    this.source,
  });

  /// Reads a [LoopModesInfo].
  factory fromJson(Map<String, Object?> json) => LoopModesInfo(
    switches: json.readObject(
      'switches',
      (switches) => {
        for (final mode in switches.keys)
          {'mode': mode}.readEnum('mode', LooperMode.values): switches
              .readObject(mode, ModeSwitch.fromJson),
      },
    ),
    lengths: {
      for (final MapEntry(:key, :value)
          in json.readNumbered<Map<String, Object?>>('lengths').entries)
        key: LoopLength.fromJson(value),
    },
    source: json.readOrNull('source'),
    sources: json.readNumbered('sources'),
    rhythm: json.readList<int>('rhythm').toSet(),
  );

  /// What a switch to each mode would do now. The mode that is on is not in
  /// it.
  final Map<LooperMode, ModeSwitch> switches;

  /// How long the recorded loops are, by their channels.
  final Map<int, LoopLength> lengths;

  /// The track that the others take their timing from in Sync and Band, or
  /// null without one.
  final int? source;

  /// The tracks that can be the [source], by their channels, and whether
  /// loops would stop for it. Empty in the other modes.
  final Map<int, bool> sources;

  /// The tracks that always play together in Band. The others take turns.
  final Set<int> rhythm;

  @override
  Map<String, Object?> toJson() => {
    'switches': {
      for (final MapEntry(:key, :value) in switches.entries)
        key.name: value.toJson(),
    },
    'lengths': numberedJson({
      for (final MapEntry(:key, :value) in lengths.entries) key: value.toJson(),
    }),
    'source': ?source,
    'sources': numberedJson(sources),
    'rhythm': [...rhythm],
  };

  @override
  List<Object?> get props => [switches, lengths, source, sources, rhythm];
}

/// What a switch to another loop mode would do.
final class ModeSwitch extends WireValue {
  /// Creates a [ModeSwitch].
  const new({this.stops = false, this.clears = const {}});

  /// Reads a [ModeSwitch].
  factory fromJson(Map<String, Object?> json) => ModeSwitch(
    stops: json.read('stops'),
    clears: json.readList<int>('clears').toSet(),
  );

  /// Whether it stops loops that play.
  final bool stops;

  /// The tracks that it clears because their loops do not fit the others.
  final Set<int> clears;

  @override
  Map<String, Object?> toJson() => {
    'stops': stops,
    'clears': [...clears],
  };

  @override
  List<Object?> get props => [stops, clears];
}

/// How long a recorded loop is.
final class LoopLength extends WireValue {
  /// Creates a [LoopLength].
  const new({required this.seconds, this.bars});

  /// Reads a [LoopLength].
  factory fromJson(Map<String, Object?> json) => LoopLength(
    seconds: json.readDouble('seconds'),
    bars: json.readOrNull('bars'),
  );

  /// Its length in seconds.
  final double seconds;

  /// Its length in bars, or null when it is no whole number of them.
  final int? bars;

  @override
  Map<String, Object?> toJson() => {'seconds': seconds, 'bars': ?bars};

  @override
  List<Object?> get props => [seconds, bars];
}
