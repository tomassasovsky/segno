part of 'playing_cubit.dart';

/// The song that is played, the part of it, and how it stands to the session
/// that the console has open.
class const PlayingState({
  /// Null when there is none.
  final Song? song,

  /// From 0.
  final int part = 0,

  /// Whether the song is that of the session the console has open.
  final bool following = false,

  /// Its number in the set, from 1. Null when it is not in the set.
  final int? number,

  /// How many songs the set has.
  final int count = 0,

  /// The song before it in the set.
  final Song? previous,

  /// The song after it in the set.
  final Song? next,

  /// The name of the session the console has open.
  final String? sessionName,

  /// Whether that is another one than the song wants, or one that no song
  /// has: what the console plays is not what the song says.
  final bool isElsewhere = false,

  /// The song's own session, when the console has it and it is not open.
  final SessionItem? offer,

  /// What the player has to answer before a session opens.
  final SessionQuestion? question,
}) extends Equatable {
  PlayingState _asking(SessionQuestion? question) => PlayingState(
    song: song,
    part: part,
    following: following,
    number: number,
    count: count,
    previous: previous,
    next: next,
    sessionName: sessionName,
    isElsewhere: isElsewhere,
    offer: offer,
    question: question,
  );

  @override
  List<Object?> get props => [
    song,
    part,
    following,
    number,
    count,
    previous,
    next,
    sessionName,
    isElsewhere,
    offer,
    question,
  ];
}

/// Opening [session] would end something. Shall it?
class const SessionQuestion({
  required final SessionItem session,

  /// Whether it would end a recording, and not only the music.
  required final bool endsRecording,

  /// The song to go to with it.
  required final String? songId,
}) extends Equatable {
  @override
  List<Object?> get props => [session, endsRecording, songId];
}
