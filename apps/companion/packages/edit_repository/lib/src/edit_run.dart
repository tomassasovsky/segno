import 'package:equatable/equatable.dart';

/// A stretch of a track that sounds without a cut. A loop that goes on from
/// one column to the next is one run.
class EditRun extends Equatable {
  /// Creates an [EditRun].
  const new({
    required this.at,
    required this.from,
    required this.length,
    required this.levels,
    this.dry = false,
  });

  /// The frame of the song it starts at.
  final int at;

  /// The frame of the track's recording it starts with.
  final int from;

  /// How long it is, in frames.
  final int length;

  /// How loud it is over its frames: straight lines from one to the next.
  final List<({int at, double gain})> levels;

  /// Whether it is from the dry stems of the track.
  final bool dry;

  @override
  List<Object?> get props => [at, from, length, levels, dry];
}

/// Columns to play over and over.
class EditLoop extends Equatable {
  /// Creates an [EditLoop].
  const new({required this.from, required this.to});

  /// The first column in it.
  final int from;

  /// The first column after it.
  final int to;

  @override
  List<Object?> get props => [from, to];
}
