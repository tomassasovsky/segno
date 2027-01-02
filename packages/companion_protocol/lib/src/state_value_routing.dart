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
