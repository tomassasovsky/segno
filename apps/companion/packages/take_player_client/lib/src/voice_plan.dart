import 'package:equatable/equatable.dart';

/// A stretch of a file to play: when, from where, how long and how loud.
///
/// One sample lasts longer than a microsecond, so a time names it exactly.
class VoicePlan extends Equatable {
  /// Creates a [VoicePlan].
  const new({
    required this.at,
    required this.from,
    required this.length,
    this.pan = 0,
    this.levels = const [VoiceLevel(Duration.zero, 1)],
  });

  /// When it starts, on the player's clock.
  final Duration at;

  /// Where in the file it starts.
  final Duration from;

  /// How long it plays.
  final Duration length;

  /// Its place from -1 (left) to 1 (right), as the console places it: the near
  /// side keeps its level and the far one gets `cos(|pan| * pi / 2)` of it.
  final double pan;

  /// How loud it is over time: straight lines from one level to the next, the
  /// first one from the start and the last one to the end. In order, and at
  /// least one.
  final List<VoiceLevel> levels;

  @override
  List<Object?> get props => [at, from, length, pan, levels];
}

/// How loud a voice is at one moment.
class VoiceLevel extends Equatable {
  /// Creates a [VoiceLevel].
  const new(this.at, this.gain);

  /// The moment, from the start of its [VoicePlan].
  final Duration at;

  /// What each sample is multiplied by: 1 leaves it as it is.
  final double gain;

  @override
  List<Object?> get props => [at, gain];
}
