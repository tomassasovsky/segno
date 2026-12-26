part of 'playing_cubit.dart';

/// The song that is played and the part of it.
class const PlayingState({
  /// Null when no song is chosen.
  final Song? song,

  /// From 0.
  final int part = 0,

  /// Whether the song is that of the session the console has open.
  final bool following = false,
}) extends Equatable {
  @override
  List<Object?> get props => [song, part, following];
}
