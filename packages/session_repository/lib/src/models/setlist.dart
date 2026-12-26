import 'package:equatable/equatable.dart';
import 'package:session_repository/src/models/session_summary.dart';

/// One song of a [Setlist]: a saved session, and what it starts with.
class SetlistSong extends Equatable {
  /// Creates a song.
  const new({required this.session, this.savedLoops = false});

  /// The session the song opens.
  final SessionId session;

  /// Whether it opens with the loops its session holds. Without them it opens
  /// with everything set up and every track empty.
  final bool savedLoops;

  /// This song with [savedLoops].
  SetlistSong startingWith({required bool savedLoops}) =>
      SetlistSong(session: session, savedLoops: savedLoops);

  @override
  List<Object?> get props => [session, savedLoops];
}

/// Saved sessions in the order they are played (SEG-309). A session is in a
/// setlist once.
class Setlist extends Equatable {
  /// Creates a setlist.
  const new({required this.id, required this.name, this.songs = const []});

  /// The setlist's identity, which a rename keeps.
  final String id;

  /// The name the player gave it.
  final String name;

  /// The songs, in order.
  final List<SetlistSong> songs;

  /// Where [session] is, or -1.
  int indexOf(SessionId session) =>
      songs.indexWhere((song) => song.session == session);

  /// This setlist with what is given.
  Setlist copyWith({String? name, List<SetlistSong>? songs}) =>
      Setlist(id: id, name: name ?? this.name, songs: songs ?? this.songs);

  @override
  List<Object?> get props => [id, name, songs];
}

/// Where a set is: the setlist being played and its song now.
class SetlistPosition extends Equatable {
  /// Creates a position.
  const new({required this.setlist, required this.song});

  /// The [Setlist.id] being played.
  final String setlist;

  /// The song now, one of its sessions.
  final SessionId song;

  @override
  List<Object?> get props => [setlist, song];
}

/// Every setlist, and the set being played, if one is.
class SavedSetlists extends Equatable {
  /// Creates the setlists.
  const new({this.setlists = const [], this.playing});

  /// The setlists, in the order they were made.
  final List<Setlist> setlists;

  /// The set being played, or null.
  final SetlistPosition? playing;

  /// The setlist [id], or null.
  Setlist? operator [](String? id) =>
      setlists.where((setlist) => setlist.id == id).firstOrNull;

  @override
  List<Object?> get props => [setlists, playing];
}
