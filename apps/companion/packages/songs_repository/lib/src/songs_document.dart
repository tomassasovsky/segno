import 'package:songs_repository/src/song_book.dart';

/// The version this app writes, and the only one it reads.
const int songsDocumentVersion = 1;

/// The document of [book] and [place].
Map<String, Object?> songsToJson(SongBook book, PlayingPlace place) => {
  'version': songsDocumentVersion,
  'setName': book.setName,
  'order': book.order,
  'songs': [
    for (final song in book.songs)
      {
        'id': song.id,
        'name': song.name,
        'bpm': ?song.bpm,
        'sessionId': ?song.sessionId,
        'sessionName': ?song.sessionName,
        'parts': [
          for (final part in song.parts)
            {
              'name': part.name,
              'bars': part.bars,
              'tracks': [...part.tracks]..sort(),
              'words': part.words,
            },
        ],
      },
  ],
  'place': {'songId': ?place.songId, 'part': place.part, 'page': ?place.page},
};

/// The book and the place in [json].
///
/// Throws: a [FormatException] when it has another version or shape.
({SongBook book, PlayingPlace place}) songsFromJson(Map<String, Object?> json) {
  if (json['version'] != songsDocumentVersion) {
    throw const FormatException('Not a version of the songs this app reads');
  }
  final place = _as<Map<String, Object?>>(json['place']);
  return (
    book: SongBook(
      setName: _as(json['setName']),
      order: _list(json['order'], _as),
      songs: _list(json['songs'], _song),
    ),
    place: PlayingPlace(
      songId: _as(place['songId']),
      part: _as(place['part']),
      page: _as(place['page']),
    ),
  );
}

Song _song(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return Song(
    id: _as(json['id']),
    name: _as(json['name']),
    bpm: _as<num?>(json['bpm'])?.toDouble(),
    sessionId: _as(json['sessionId']),
    sessionName: _as(json['sessionName']),
    parts: _list(json['parts'], _part),
  );
}

SongPart _part(Object? value) {
  final json = _as<Map<String, Object?>>(value);
  return SongPart(
    name: _as(json['name']),
    bars: _as(json['bars']),
    tracks: _list<int>(json['tracks'], _as).toSet(),
    words: _as(json['words']),
  );
}

List<T> _list<T>(Object? value, T Function(Object? value) read) =>
    _as<List<Object?>>(value).map(read).toList();

// The words are the player's own, so the error does not say them.
T _as<T>(Object? value) => value is T
    ? value
    : throw FormatException('Expected $T, not ${value.runtimeType}');
