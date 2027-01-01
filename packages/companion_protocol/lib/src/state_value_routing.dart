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
