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

  /// The songs of the set, in the order to play them.
  List<Song> get inSet => [for (final id in order) ?song(id)];

  /// The songs that are not in the set.
  List<Song> get notInSet => [
    for (final song in songs)
      if (!order.contains(song.id)) song,
  ];

  /// An id that no song has yet.
  String get freeSongId {
    var number = songs.length + 1;
    while (song('song-$number') != null) {
      number++;
    }
    return 'song-$number';
  }

  /// The song [id], or null when there is none.
  Song? song(String? id) => songs.where((song) => song.id == id).firstOrNull;

  /// This book with other parts of it.
  SongBook copyWith({
    String? setName,
    List<String>? order,
    List<Song>? songs,
  }) => SongBook(
    setName: setName ?? this.setName,
    order: order ?? this.order,
    songs: songs ?? this.songs,
  );

  /// This book with [song] in the place of the one with its id, or after the
  /// others when it is new.
  SongBook withSong(Song song) => copyWith(
    songs: this.song(song.id) == null
        ? [...songs, song]
        : [
            for (final other in songs)
              if (other.id == song.id) song else other,
          ],
  );

  /// This book without the song [id], in the set and out of it.
  SongBook withoutSong(String id) => copyWith(
    order: _without(id),
    songs: [
      for (final song in songs)
        if (song.id != id) song,
    ],
  );

  /// This book with the song [id] at [to] in the set, counted without it, or
  /// at the end when [to] is null. The song may be new in the set.
  SongBook withInSet(String id, {int? to}) {
    final others = _without(id);
    return copyWith(
      order: others..insert((to ?? others.length).clamp(0, others.length), id),
    );
  }

  List<String> _without(String id) => [
    for (final other in order)
      if (other != id) other,
  ];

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

  /// This song with another name, tempo or other parts.
  Song copyWith({String? name, double? bpm, List<SongPart>? parts}) => Song(
    id: id,
    name: name ?? this.name,
    parts: parts ?? this.parts,
    bpm: bpm ?? this.bpm,
    sessionId: sessionId,
    sessionName: sessionName,
  );

  /// This song with the session [id] of the console, which is called [name]
  /// now.
  Song linkedTo(String id, {required String name}) => Song(
    id: this.id,
    name: this.name,
    parts: parts,
    bpm: bpm,
    sessionId: id,
    sessionName: name,
  );

  /// This song with no session.
  Song unlinked() => Song(id: id, name: name, parts: parts, bpm: bpm);

  /// This song with [part] at [index].
  Song withPart(int index, SongPart part) =>
      copyWith(parts: [...parts]..[index] = part);

  /// This song with the part at [index] once more, right after it.
  Song withPartCopied(int index) =>
      copyWith(parts: [...parts]..insert(index + 1, parts[index]));

  /// This song with the part at [from] at [to], counted without it.
  Song withPartMoved(int from, int to) {
    final moved = [...parts];
    final part = moved.removeAt(from);
    return copyWith(parts: moved..insert(to.clamp(0, moved.length), part));
  }

  /// This song without the part at [index]. The last one stays.
  Song withoutPart(int index) =>
      parts.length == 1 ? this : copyWith(parts: [...parts]..removeAt(index));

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

  /// This part with something else in it.
  SongPart copyWith({
    String? name,
    int? bars,
    Set<int>? tracks,
    String? words,
  }) => SongPart(
    name: name ?? this.name,
    bars: bars ?? this.bars,
    tracks: tracks ?? this.tracks,
    words: words ?? this.words,
  );

  /// This part with the track [channel] in when it was out, and out when it
  /// was in.
  SongPart withTrackSwitched(int channel) => copyWith(
    tracks: tracks.contains(channel)
        ? tracks.difference({channel})
        : {...tracks, channel},
  );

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

  /// This place on another [page].
  PlayingPlace onPage(String page) =>
      PlayingPlace(songId: songId, part: part, page: page);

  /// This place at another [part] of the same song.
  PlayingPlace atPart(int part) =>
      PlayingPlace(songId: songId, part: part, page: page);

  /// This place at the first part of the song [id].
  PlayingPlace atSong(String id) => PlayingPlace(songId: id, page: page);

  @override
  List<Object?> get props => [songId, part, page];
}
