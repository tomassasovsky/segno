part of 'setlists_cubit.dart';

/// The setlists, the set being played, and the song it waits to open.
class SetlistsState extends Equatable {
  /// Creates a [SetlistsState].
  const new({
    this.saved = const SavedSetlists(),
    this.waiting,
    this.opening,
    this.saveFailed = false,
  });

  /// Every setlist and the set being played, as written.
  final SavedSetlists saved;

  /// The song that opens once the loops stop, or null.
  final SessionId? waiting;

  /// The song that was asked to open and has not yet.
  final SetlistPosition? opening;

  /// Whether the last change could not be written; it was taken back.
  final bool saveFailed;

  /// Every setlist.
  List<Setlist> get setlists => saved.setlists;

  /// The setlist being played, or null while no set runs.
  Setlist? get playing => saved[saved.playing?.setlist];

  /// The set's song now, or null while no set runs.
  SessionId? get now => saved.playing?.song;

  /// The song [step] from the one now, or null past either end.
  SetlistSong? songBy(int step) {
    final songs = playing?.songs;
    if (songs == null) return null;
    final at = songs.indexWhere((song) => song.session == now) + step;
    return at < 0 || at >= songs.length ? null : songs[at];
  }

  @override
  List<Object?> get props => [saved, waiting, opening, saveFailed];
}
