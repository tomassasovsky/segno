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
}

/// Where pedals are. The first two stages are the spots a board can be opened
/// for, and all three are chains.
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
      _ => null,
    };
  }

  /// What it is part of.
  final BoardStage stage;

  /// The track or the input, from 0.
  final int index;

  /// The lane of a [BoardStage.loop], else null.
  final int? lane;

  /// How messages write it: `track:0`, `input:32`, `loop:0:1`.
  String get text => [stage.name, index, ?lane].join(':');

  @override
  List<Object?> get props => [stage, index, lane];
}
