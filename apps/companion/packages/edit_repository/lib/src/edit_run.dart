import 'package:equatable/equatable.dart';

/// A level at one frame, from the start of what it is of.
typedef EditLevel = ({int at, double gain});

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

  /// How loud it is over its frames: straight lines from one to the next, the
  /// first one from the start and the last one to the end.
  final List<EditLevel> levels;

  /// Whether it is from the dry stems of the track.
  final bool dry;

  /// The frame of the song after its last one.
  int get end => at + length;

  /// How loud it is at [frame] of it.
  double gainAt(int frame) {
    var before = levels.first;
    for (final level in levels) {
      if (level.at > frame) {
        final part = (frame - before.at) / (level.at - before.at);
        return before.gain + (level.gain - before.gain) * part;
      }
      before = level;
    }
    return before.gain;
  }

  /// Only the frames of it from [start] up to [end], with the same levels.
  EditRun cut(int start, int end) => EditRun(
    at: at + start,
    from: from + start,
    length: end - start,
    levels: [
      (at: 0, gain: gainAt(start)),
      for (final level in levels)
        if (level.at > start && level.at < end)
          (at: level.at - start, gain: level.gain),
      if (levels.last.at > start) (at: end - start, gain: gainAt(end)),
    ],
    dry: dry,
  );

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
