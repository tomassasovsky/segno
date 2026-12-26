import 'package:companion_protocol/src/wire.dart';

/// The highest levels since the last ones, each 0 to 255.
class LiveLevels extends WireValue {
  /// Creates a [LiveLevels].
  const new({required this.tracks, required this.inputs});

  /// Reads a [LiveLevels].
  factory fromJson(Map<String, Object?> json) => LiveLevels(
    tracks: json.readList('tracks'),
    inputs: json.readNumbered('inputs'),
  );

  /// The level of each track, by its channel.
  final List<int> tracks;

  /// The level of each input, by its id.
  final Map<int, int> inputs;

  @override
  Map<String, Object?> toJson() => {
    'tracks': tracks,
    'inputs': numberedJson(inputs),
  };

  @override
  List<Object?> get props => [tracks, inputs];
}

/// Where a loop was at one moment, and how it moves from there.
class LoopAnchor extends WireValue {
  /// Creates a [LoopAnchor].
  const new({
    required this.at,
    required this.position,
    required this.lapMicros,
    this.running = true,
    this.reversed = false,
  });

  /// Reads a [LoopAnchor] of a message sent for [at].
  factory fromJson(Map<String, Object?> json, {required int at}) => LoopAnchor(
    at: at,
    position: json.readDouble('p'),
    lapMicros: json.read('us'),
    running: json.read('run'),
    reversed: json.read('rev'),
  );

  /// The moment, in console time (µs).
  final int at;

  /// Where it was then, 0 to 1.
  final double position;

  /// How long one round takes, in µs.
  final int lapMicros;

  /// Whether it moves.
  final bool running;

  /// Whether it runs backwards.
  final bool reversed;

  /// Where it is at [consoleMicros], 0 to just under 1.
  double positionAt(int consoleMicros) {
    if (!running || lapMicros <= 0) return position;
    final moved = (consoleMicros - at) / lapMicros;
    final place = (reversed ? position - moved : position + moved) % 1;
    // A hair before 0 rounds up to 1 itself.
    return place < 1 ? place : 0;
  }

  /// Its JSON without [at], which its message says once for all of them.
  @override
  Map<String, Object?> toJson() => {
    'p': position,
    'us': lapMicros,
    'run': running,
    'rev': reversed,
  };

  @override
  List<Object?> get props => [at, position, lapMicros, running, reversed];
}
