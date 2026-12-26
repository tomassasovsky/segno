import 'package:equatable/equatable.dart';

/// The songs on this device, and the set to play.
class SongBook extends Equatable {
  /// Creates a [SongBook].
  const new({this.setName = '', this.order = const [], this.songs = const []});

  /// The longest name of a set or a song.
  static const int maxNameLength = 32;

  /// The longest name of a part.
  static const int maxPartNameLength = 14;

  /// The most bars of a part. The fewest is 1.
  static const int maxBars = 32;

  /// The name of the set.
  final String setName;

  /// The ids of the songs in the set, in the order to play them. Each is once
  /// in it, and is one of [songs].
  final List<String> order;

  /// Every song, in the set or not.
  final List<Song> songs;

  @override
  List<Object?> get props => [setName, order, songs];
}

/// A song: what to play when, and what to sing.
class Song extends Equatable {
  /// Creates a [Song].
  const new({
    required this.id,
    required this.name,
    required this.parts,
    this.bpm,
    this.sessionId,
    this.sessionName,
  });

  /// Its id on this device.
  final String id;

  /// Its name.
  final String name;

  /// Its parts, in the order to play them. It has at least one.
  final List<SongPart> parts;

  /// Its tempo, or null when it is not known.
  final double? bpm;

  /// The session on the console with its sounds and loops, or null.
  final String? sessionId;

  /// The name that session had when it was seen last.
  final String? sessionName;

  @override
  List<Object?> get props => [id, name, parts, bpm, sessionId, sessionName];
}

/// A part of a [Song], such as a verse.
class SongPart extends Equatable {
  /// Creates a [SongPart].
  const new({
    required this.name,
    required this.bars,
    this.tracks = const {},
    this.words = '',
  });

  /// Its name.
  final String name;

  /// How long it is.
  final int bars;

  /// The channels of the tracks that play in it.
  final Set<int> tracks;

  /// Its words, one line for each line on the screen.
  final String words;

  @override
  List<Object?> get props => [name, bars, tracks, words];
}

/// Where the player is: a song, a part of it and a page of the app.
class PlayingPlace extends Equatable {
  /// Creates a [PlayingPlace].
  const new({this.songId, this.part = 0, this.page});

  /// The song, or null when none is chosen.
  final String? songId;

  /// The part of it, from 0.
  final int part;

  /// The app's own name for the page, or null before the first one.
  final String? page;

  @override
  List<Object?> get props => [songId, part, page];
}
