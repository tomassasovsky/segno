import 'package:equatable/equatable.dart';
import 'package:songs_repository/songs_repository.dart';

/// Where the words of a song are at one moment.
class const WordsPlace({
  /// The part, from 0.
  final int part = 0,

  /// The line of it that is sung, from 0. Always 0 in a part without words.
  final int line = 0,

  /// Whether the words go with the loops. While the loops stand still they
  /// wait at the start of the part.
  final bool isOn = false,

  /// Whether the part repeats until the player goes on.
  final bool isStaying = false,

  /// The part that the player goes to at the next bar line.
  final int? goingTo,

  /// The bars until another part begins, this one counted.
  final int barsLeft = 0,

  /// When the part began and when it ends, on the time that was asked with.
  /// Null while nothing moves.
  final ({int from, int to})? span,
}) extends Equatable {
  /// How much of the part has passed at [now], from 0 to 1.
  double progressAt(int now) => switch (span) {
    null => 0,
    (:final from, :final to) => ((now - from) / (to - from)).clamp(0, 1),
  };

  @override
  List<Object?> get props => [
    part,
    line,
    isOn,
    isStaying,
    goingTo,
    barsLeft,
    span,
  ];
}

extension WordsOfPart on SongPart {
  /// The lines to sing.
  List<String> get lines => [
    for (final line in words.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
}
