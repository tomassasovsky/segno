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

/// What the footswitches turn on and off in FX mode.
final class FootswitchesInfo extends StateValue {
  /// Creates a [FootswitchesInfo].
  const new(this.switches);

  /// Reads a [FootswitchesInfo].
  factory fromJson(Map<String, Object?> json) =>
      FootswitchesInfo(json.readObjects('switches', FootswitchInfo.fromJson));

  /// Every footswitch, in the order that they are offered in.
  final List<FootswitchInfo> switches;

  /// Those that turn the pedal at [slot] in [chain], or the whole board
  /// without one.
  Iterable<FootswitchInfo> turning(String chain, {String? slot}) {
    final turn = FootswitchTurn(chain: chain, slot: slot);
    return switches.where((each) => each.turns.contains(turn));
  }

  @override
  Map<String, Object?> toJson() => {'switches': _jsonOf(switches)};

  @override
  List<Object?> get props => [switches];
}

/// One footswitch.
final class FootswitchInfo extends WireValue {
  /// Creates a [FootswitchInfo].
  const new({
    required this.id,
    required this.name,
    required this.plugged,
    required this.turns,
  });

  /// Reads a [FootswitchInfo].
  factory fromJson(Map<String, Object?> json) => FootswitchInfo(
    id: json.read('id'),
    name: json.read('name'),
    plugged: json.read('plugged'),
    turns: json.readObjects('turns', FootswitchTurn.fromJson),
  );

  /// What a command calls it.
  final String id;

  /// What the player calls it: the number of its track, or its jack.
  final String name;

  /// Whether it can be pressed. One of the console always can.
  final bool plugged;

  /// What it turns.
  final List<FootswitchTurn> turns;

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'plugged': plugged,
    'turns': _jsonOf(turns),
  };

  @override
  List<Object?> get props => [id, name, plugged, turns];
}

/// A pedal or a whole board that a footswitch turns.
final class FootswitchTurn extends WireValue {
  /// Creates a [FootswitchTurn].
  const new({required this.chain, this.slot});

  /// Reads a [FootswitchTurn].
  factory fromJson(Map<String, Object?> json) =>
      FootswitchTurn(chain: json.read('chain'), slot: json.readOrNull('slot'));

  /// The chain that the pedal is in, a `BoardPlace.text`, or the whole board.
  final String chain;

  /// The pedal, by its `PedalInfo.slot`, or null for the whole board.
  final String? slot;

  @override
  Map<String, Object?> toJson() => {'chain': chain, 'slot': ?slot};

  @override
  List<Object?> get props => [chain, slot];
}
