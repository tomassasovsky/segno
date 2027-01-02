part of 'outputs_cubit.dart';

/// The outputs of the console, and what plays in them.
class const OutputsState({
  /// In the order of the console. None while it has no interface open.
  final List<OutputInfo> outputs = const [],

  /// The inputs, the tracks, the backing track and the click, in this order.
  final List<OutputSource> sources = const [],
}) extends Equatable {
  /// Whether there is an output to play in.
  bool get hasOutputs => outputs.isNotEmpty;

  /// What the console says of [source], or null when it does not have it.
  OutputSource? find(PlaySource source) {
    for (final each in sources) {
      if (each.source == source) return each;
    }
    return null;
  }

  /// The output with [id], or null when the console does not have it.
  OutputInfo? output(int id) {
    for (final each in outputs) {
      if (each.id == id) return each;
    }
    return null;
  }

  @override
  List<Object?> get props => [outputs, sources];
}

/// Something that plays in outputs.
class const OutputSource({
  required final PlaySource source,

  /// The [OutputInfo.id] of each output it plays in.
  required final List<int> plays,

  /// What the player calls an input or a track. Null for the others.
  final String? name,

  /// What is plugged into an input.
  final InputSource? plugged,

  /// The track whose colour it has: its own, or the first that an input
  /// records to.
  final int? track,

  /// When an input is heard live. Null for the others, and for a console that
  /// cannot change it from here.
  final InputHeard? heard,

  /// When the pedals of a track are heard on its live inputs. Null for the
  /// others, and for a console that did not say.
  final MonitorThrough? through,
}) extends Equatable {
  @override
  List<Object?> get props => [
    source,
    plays,
    name,
    plugged,
    track,
    heard,
    through,
  ];
}
