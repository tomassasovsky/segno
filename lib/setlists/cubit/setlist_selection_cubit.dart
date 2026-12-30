import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:session_repository/session_repository.dart';

/// What the Library's Setlists section shows: the setlist and the song
/// picked. Either is null until one is picked, and the page then shows the one
/// [shownSetlist] and [shownSong] give.
class SetlistSelection extends Equatable {
  /// Creates a [SetlistSelection].
  const new({this.setlist, this.song});

  /// The [Setlist.id] picked.
  final String? setlist;

  /// The song picked in it.
  final SessionId? song;

  /// The setlist shown of [saved]: the one picked, else the one being played,
  /// else the first.
  Setlist? shownSetlist(SavedSetlists saved) =>
      saved[setlist] ??
      saved[saved.playing?.setlist] ??
      saved.setlists.firstOrNull;

  /// The song shown of [shownSetlist]: the one picked, else the one now, else
  /// the first.
  SetlistSong? shownSong(SavedSetlists saved) {
    final shown = shownSetlist(saved);
    if (shown == null) return null;
    final now = saved.playing?.setlist == shown.id ? saved.playing?.song : null;
    for (final id in [song, now]) {
      final at = id == null ? -1 : shown.indexOf(id);
      if (at >= 0) return shown.songs[at];
    }
    return shown.songs.firstOrNull;
  }

  @override
  List<Object?> get props => [setlist, song];
}

/// Holds the [SetlistSelection] while the Library is open.
class SetlistSelectionCubit extends Cubit<SetlistSelection> {
  /// Creates a [SetlistSelectionCubit] with nothing picked.
  new() : super(const SetlistSelection());

  /// Shows the setlist [id].
  void pickSetlist(String id) => emit(SetlistSelection(setlist: id));

  /// Shows the song [song] of the setlist [setlist].
  void pickSong(String setlist, SessionId song) =>
      emit(SetlistSelection(setlist: setlist, song: song));
}
