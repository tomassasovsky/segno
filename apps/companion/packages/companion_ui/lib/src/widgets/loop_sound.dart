import 'package:flutter/foundation.dart';

/// What is heard of the loop that a slider turns. Without one a slider stands
/// still.
@immutable
class LoopSound {
  /// Creates a [LoopSound].
  const new({
    required this.peaks,
    required this.position,
    required this.isPlaying,
    this.repeats = true,
  });

  /// The loudest points of the loop, 0 to 255, evenly over it.
  final Uint8List peaks;

  /// Tells where in the loop the music is, 0 to 1. It is asked in each frame
  /// while [isPlaying].
  final ValueGetter<double> position;

  /// Whether the loop is heard now.
  final bool isPlaying;

  /// Whether it starts again after its end. A whole take does not.
  final bool repeats;
}
