part of 'state_value.dart';

/// Where everything plays.
final class RoutingInfo extends StateValue {
  /// Creates a [RoutingInfo].
  const new({required this.outputs, required this.plays});

  /// Reads a [RoutingInfo].
  factory fromJson(Map<String, Object?> json) {
    final plays = json.read<Map<String, Object?>>('plays');
    return RoutingInfo(
      outputs: json.readObjects('outputs', OutputInfo.fromJson),
      plays: {for (final source in plays.keys) source: plays.readList(source)},
    );
  }

  /// The outputs of the interface, in order. None while none is open.
  final List<OutputInfo> outputs;

  /// The [OutputInfo.id] of each output that a source is heard in, by its
  /// `PlaySource.text`. Every source is here. An input that is never heard live
  /// plays in none.
  final Map<String, List<int>> plays;

  @override
  Map<String, Object?> toJson() => {
    'outputs': _jsonOf(outputs),
    'plays': plays,
  };

  @override
  List<Object?> get props => [outputs, plays];
}

/// One output: two jacks, or one when the interface has no second.
final class OutputInfo extends WireValue {
  /// Creates an [OutputInfo].
  const new({required this.id, required this.name, required this.jacks});

  /// Reads an [OutputInfo].
  factory fromJson(Map<String, Object?> json) => OutputInfo(
    id: json.read('id'),
    name: json.read('name'),
    jacks: json.read('jacks'),
  );

  /// Which output it is, from 0.
  final int id;

  /// What the player calls it, or [jacks] when it has no name.
  final String name;

  /// Its jacks, such as "Outputs 1–2".
  final String jacks;

  @override
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'jacks': jacks};

  @override
  List<Object?> get props => [id, name, jacks];
}

/// How an output sounds, whatever plays in it.
final class OutputMixInfo extends StateValue {
  /// Creates an [OutputMixInfo].
  const new({
    required this.gain,
    required this.pan,
    required this.muted,
    required this.mono,
  });

  /// Reads an [OutputMixInfo].
  factory fromJson(Map<String, Object?> json) => OutputMixInfo(
    gain: json.readDouble('gain'),
    pan: json.readDouble('pan'),
    muted: json.read('muted'),
    mono: json.read('mono'),
  );

  /// Its linear gain, 0 to 1.
  final double gain;

  /// The balance between its jacks, -1 to 1. It is kept while [mono].
  final double pan;

  /// Whether it is silent.
  final bool muted;

  /// Whether both jacks play the same.
  final bool mono;

  @override
  Map<String, Object?> toJson() => {
    'gain': gain,
    'pan': pan,
    'muted': muted,
    'mono': mono,
  };

  @override
  List<Object?> get props => [gain, pan, muted, mono];
}

/// How the backing track sounds.
final class BackingInfo extends StateValue {
  /// Creates a [BackingInfo].
  const new({required this.gain, required this.pan});

  /// Reads a [BackingInfo].
  factory fromJson(Map<String, Object?> json) =>
      BackingInfo(gain: json.readDouble('gain'), pan: json.readDouble('pan'));

  /// Its linear gain, 0 to 2.
  final double gain;

  /// Its balance, -1 to 1.
  final double pan;

  @override
  Map<String, Object?> toJson() => {'gain': gain, 'pan': pan};

  @override
  List<Object?> get props => [gain, pan];
}

/// Where the click is between left and right. How loud it is, `ClickInfo` says.
final class ClickPanInfo extends StateValue {
  /// Creates a [ClickPanInfo].
  const new({required this.pan});

  /// Reads a [ClickPanInfo].
  factory fromJson(Map<String, Object?> json) =>
      ClickPanInfo(pan: json.readDouble('pan'));

  /// -1 to 1.
  final double pan;

  @override
  Map<String, Object?> toJson() => {'pan': pan};

  @override
  List<Object?> get props => [pan];
}

/// How each track is listened to, beside its level and its mute.
final class ListenInfo extends StateValue {
  /// Creates a [ListenInfo].
  const new(this.tracks);

  /// Reads a [ListenInfo].
  factory fromJson(Map<String, Object?> json) =>
      ListenInfo(json.readObjects('tracks', TrackListen.fromJson));

  /// Every track, by its channel.
  final List<TrackListen> tracks;

  /// Whether the track at [channel] is silent because others play alone.
  bool silences(int channel) =>
      tracks.any((track) => track.solo) &&
      !(tracks.elementAtOrNull(channel)?.solo ?? false);

  @override
  Map<String, Object?> toJson() => {'tracks': _jsonOf(tracks)};

  @override
  List<Object?> get props => [tracks];
}

/// How one track is listened to.
final class TrackListen extends WireValue {
  /// Creates a [TrackListen].
  const new({required this.solo, required this.through});

  /// Reads a [TrackListen].
  factory fromJson(Map<String, Object?> json) => TrackListen(
    solo: json.read('solo'),
    through: json.readEnum('through', MonitorThrough.values),
  );

  /// Whether it plays alone. While any track does, the others are silent.
  final bool solo;

  /// When its pedals are heard on the inputs it records.
  final MonitorThrough through;

  @override
  Map<String, Object?> toJson() => {'solo': solo, 'through': through.name};

  @override
  List<Object?> get props => [solo, through];
}

/// The boards that several sources run through: the one of all tracks and the
/// one of each output.
final class SharedBoardsInfo extends StateValue {
  /// Creates a [SharedBoardsInfo].
  const new(this.looks);

  /// Reads a [SharedBoardsInfo].
  factory fromJson(Map<String, Object?> json) {
    final looks = json.read<Map<String, Object?>>('looks');
    return SharedBoardsInfo({
      for (final place in looks.keys)
        place: looks.readObjects(place, LookInfo.fromJson),
    });
  }

  /// The pedals of each, by its `BoardPlace.text`. One without pedals is here
  /// too.
  final Map<String, List<LookInfo>> looks;

  @override
  Map<String, Object?> toJson() => {
    'looks': {
      for (final MapEntry(key: place, value: looks) in looks.entries)
        place: _jsonOf(looks),
    },
  };

  @override
  List<Object?> get props => [looks];
}
