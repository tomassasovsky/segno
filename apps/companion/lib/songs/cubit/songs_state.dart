part of 'songs_cubit.dart';

/// The songs, the one that is open, and what the console says about it.
class const SongsState({
  /// Whether the songs were read. Until then there is nothing to show, not
  /// even that there are none.
  final bool isReady = false,

  /// With what is being typed in it.
  final SongBook book = const SongBook(),

  /// The song that is open. Null only when there is none.
  final Song? song,

  /// The chosen part of it, from 0.
  final int part = 0,
  final bool canUndo = false,

  /// How many tracks the console has.
  final int trackCount = _drawnTracks,

  /// What the console calls its tracks now, by their channel.
  final Map<int, String> trackNames = const {},

  /// The sessions of the console. Null while it has not said them.
  final SessionsInfo? sessions,
}) extends Equatable {
  static const int _drawnTracks = 8;

  /// The session of [song], when the console has it.
  SessionItem? sessionOf(Song song) =>
      sessions?.items.where((item) => item.id == song.sessionId).firstOrNull;

  /// Whether the console does not have the session of [song]: it was deleted,
  /// or is on another one.
  bool isSessionGone(Song song) =>
      sessions != null && song.sessionId != null && sessionOf(song) == null;

  /// What the console calls the track at [channel]. Null when it says so for
  /// another session than that of the open song.
  String? trackName(int channel) => switch (sessions) {
    final sessions? when sessions.current == song?.sessionId =>
      trackNames[channel],
    _ => null,
  };

  @override
  List<Object?> get props => [
    isReady,
    book,
    song,
    part,
    canUndo,
    trackCount,
    trackNames,
    sessions,
  ];
}
