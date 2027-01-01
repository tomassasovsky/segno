part of 'state_value.dart';

/// How long Fade takes.
final class FadeInfo extends StateValue {
  /// Creates a [FadeInfo].
  const new({required this.unit, required this.time, required this.own});

  /// Reads a [FadeInfo].
  factory fromJson(Map<String, Object?> json) => FadeInfo(
    unit: json.readEnum('unit', FadeUnit.values),
    time: json.readDouble('time'),
    own: {
      for (final MapEntry(key: channel, :value)
          in json.readNumbered<num>('own').entries)
        channel: value.toDouble(),
    },
  );

  /// What the times count in, for every track.
  final FadeUnit unit;

  /// The time of each track without one of its [own].
  final double time;

  /// The times that tracks have of their own, by their channels.
  final Map<int, double> own;

  /// The time of the track at [channel].
  double of(int channel) => own[channel] ?? time;

  @override
  Map<String, Object?> toJson() => {
    'unit': unit.name,
    'time': time,
    'own': numberedJson(own),
  };

  @override
  List<Object?> get props => [unit, time, own];
}

/// Which way the tracks play.
final class DirectionsInfo extends StateValue {
  /// Creates a [DirectionsInfo].
  const new(this.tracks);

  /// Reads a [DirectionsInfo].
  factory fromJson(Map<String, Object?> json) =>
      DirectionsInfo(json.readObjects('tracks', TrackDirection.fromJson));

  /// Every track, by its channel.
  final List<TrackDirection> tracks;

  @override
  Map<String, Object?> toJson() => {'tracks': _jsonOf(tracks)};

  @override
  List<Object?> get props => [tracks];
}

/// Which way one track plays.
final class TrackDirection extends WireValue {
  /// Creates a [TrackDirection].
  const new({required this.reversed, required this.canTurn});

  /// Reads a [TrackDirection].
  factory fromJson(Map<String, Object?> json) => TrackDirection(
    reversed: json.read('reversed'),
    canTurn: json.read('canTurn'),
  );

  /// Whether it plays backwards.
  final bool reversed;

  /// Whether it can turn around now. An empty track has no direction, and one
  /// that records keeps its own.
  final bool canTurn;

  @override
  Map<String, Object?> toJson() => {'reversed': reversed, 'canTurn': canTurn};

  @override
  List<Object?> get props => [reversed, canTurn];
}

/// Whether the echoes of pedals ring out after Stop.
enum Trails {
  /// They all do.
  on,

  /// None does.
  off,

  /// Those of some pedals do.
  mixed,
}

/// The [Trails] of the boards that have them.
final class TrailsInfo extends StateValue {
  /// Creates a [TrailsInfo].
  const new(this.spots);

  /// Reads a [TrailsInfo].
  factory fromJson(Map<String, Object?> json) {
    final spots = json.read<Map<String, Object?>>('spots');
    return TrailsInfo({
      for (final spot in spots.keys) spot: spots.readEnum(spot, Trails.values),
    });
  }

  /// Those of each input and track with pedals, by its `BoardPlace.text`.
  final Map<String, Trails> spots;

  @override
  Map<String, Object?> toJson() => {
    'spots': {
      for (final MapEntry(key: spot, value: trails) in spots.entries)
        spot: trails.name,
    },
  };

  @override
  List<Object?> get props => [spots];
}
