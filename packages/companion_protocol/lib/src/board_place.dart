import 'package:companion_protocol/src/wire.dart';
import 'package:equatable/equatable.dart';

/// What a [BoardPlace] is part of.
enum BoardStage {
  /// A track's own pedals.
  track,

  /// An input's pedals.
  input,

  /// The pedals of what one lane of a track recorded.
  loop,

  /// The pedals of everything the tracks play together.
  allTracks,

  /// The pedals of everything an output plays.
  output,
}

/// Where pedals are. Each is a chain, and each but a [BoardStage.loop] is a
/// spot that a board can be opened for.
///
/// Messages carry its [text]: a place the console does not have is a
/// `notFound` there, not a broken message.
class BoardPlace extends Equatable {
  /// The place of track [index].
  const new track(this.index) : stage = BoardStage.track, lane = null;

  /// The place of input [index].
  const new input(this.index) : stage = BoardStage.input, lane = null;

  /// The place of what [lane] of track [index] recorded.
  const new loop(this.index, int this.lane) : stage = BoardStage.loop;

  /// The place of everything the tracks play together.
  const new allTracks() : stage = BoardStage.allTracks, index = 0, lane = null;

  /// The place of output [index].
  const new output(this.index) : stage = BoardStage.output, lane = null;

  /// Reads a [text], or returns null when it is none.
  static BoardPlace? tryParse(String text) {
    final parts = text.split(':');
    final numbers = [for (final part in parts.skip(1)) parseWireInt(part)];
    return switch ((parts.first, numbers)) {
      ('track', [final int index]) => BoardPlace.track(index),
      ('input', [final int index]) => BoardPlace.input(index),
      ('loop', [final int index, final int lane]) => BoardPlace.loop(
        index,
        lane,
      ),
      ('allTracks', []) => const BoardPlace.allTracks(),
      ('output', [final int index]) => BoardPlace.output(index),
      _ => null,
    };
  }

  /// What it is part of.
  final BoardStage stage;

  /// The track, the input or the output, from 0. There is only one
  /// [BoardStage.allTracks].
  final int index;

  /// The lane of a [BoardStage.loop], else null.
  final int? lane;

  /// How messages write it: `track:0`, `input:32`, `loop:0:1`, `allTracks`,
  /// `output:1`.
  String get text =>
      [stage.name, if (stage != BoardStage.allTracks) index, ?lane].join(':');

  @override
  List<Object?> get props => [stage, index, lane];
}
