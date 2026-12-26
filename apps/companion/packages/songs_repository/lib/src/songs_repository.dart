import 'dart:async';

import 'package:characters/characters.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:songs_repository/src/latest.dart';
import 'package:songs_repository/src/song_book.dart';
import 'package:songs_repository/src/songs_document.dart';

/// Keeps the songs and the set, and where the player is in them.
///
/// Both live on this device only. The console is told nothing of them.
class SongsRepository {
  /// Creates a [SongsRepository].
  new({required this._documents});

  static const String _document = 'songs';
  static const Duration _saveDelay = Duration(milliseconds: 250);
  static const int _maxUndo = 40;

  final DocumentStore _documents;
  final Latest<SongBook> _book = Latest(const SongBook());
  final Latest<PlayingPlace> _place = Latest(const PlayingPlace());
  final Latest<bool> _canUndo = Latest(false);
  final StreamController<SongsException> _failures =
      StreamController.broadcast();

  /// The books before each change, the oldest first.
  final List<SongBook> _past = [];

  Future<void>? _loading;
  bool _loaded = false;

  /// Whether a document that could not be read still has the name.
  bool _unreadable = false;

  Timer? _saveTimer;
  bool _saving = false;

  /// The songs now, and again after each change.
  Stream<SongBook> get book => _book.stream;

  /// Reads the songs and the place, once. A second call answers as the first.
  ///
  /// Throws: a [SongsException] when the songs cannot be read. They are set
  /// aside then, and the book starts empty.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final json = await _documents.read(_document);
      if (json == null) return;
      final kept = songsFromJson(json);
      _book.value = _fitBook(kept.book);
      _place.value = _fitPlace(kept.place, _book.value);
    } on DocumentStoreException {
      await _startEmpty();
    } on FormatException {
      await _startEmpty();
    } finally {
      _loaded = true;
    }
  }

  Future<Never> _startEmpty() async {
    _unreadable = true;
    try {
      await _freeDocument();
    } on DocumentStoreException {
      // The next save tries again, and writes nothing until it works.
    }
    throw const SongsException();
  }

  /// Puts what [edit] makes of the book in its place, as one step to [undo].
  /// Names and bars past the limits of a [SongBook] are cut to them.
  ///
  /// It is on the screen at once and on this device a moment later. [failures]
  /// says when that did not work.
  Future<void> change(SongBook Function(SongBook book) edit) async {
    if (!_loaded) await _untilLoaded();
    final before = _book.value;
    final after = _fitBook(edit(before));
    if (after == before) return;
    _past.add(before);
    if (_past.length > _maxUndo) _past.removeAt(0);
    _show(after);
  }

  /// Takes the last [change] back. It does nothing without one.
  Future<void> undo() async {
    if (_past.isNotEmpty) _show(_past.removeLast());
  }

  /// Whether [undo] has a change to take back, now and again at each change.
  Stream<bool> get canUndo => _canUndo.stream;

  /// Keeps the [names] that the sessions of the console have now, by their id,
  /// in the songs with one of them. That is no step to [undo], which does not
  /// bring an old name back either.
  Future<void> keepSessionNames(Map<String, String> names) async {
    if (!_loaded) await _untilLoaded();
    for (final (index, book) in _past.indexed) {
      _past[index] = _named(book, names);
    }
    final after = _named(_book.value, names);
    if (after != _book.value) _show(after);
  }

  /// The place now, and again after each change.
  Stream<PlayingPlace> get place => _place.stream;

  /// Moves the player to what [move] makes of the place. A killed app opens
  /// there again.
  ///
  /// A song that is not there becomes the first of the set, and a part past
  /// the last one becomes the last.
  Future<void> setPlace(PlayingPlace Function(PlayingPlace place) move) async {
    if (!_loaded) await _untilLoaded();
    final after = _fitPlace(move(_place.value), _book.value);
    if (after == _place.value) return;
    _place.value = after;
    _saveSoon();
  }

  /// The times that the songs could not be kept on this device. They are still
  /// in the app then, and the next change tries again.
  Stream<SongsException> get failures => _failures.stream;

  // A change before the songs are read would be lost to them, so it waits.
  Future<void> _untilLoaded() async {
    try {
      await load();
    } on SongsException {
      // Whoever calls load is told.
    }
  }

  void _show(SongBook book) {
    // The place goes first, so that nobody sees one in a song that is gone.
    _place.value = _fitPlace(_place.value, book);
    _book.value = book;
    _canUndo.value = _past.isNotEmpty;
    _saveSoon();
  }

  void _saveSoon() {
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDelay, () => unawaited(_save()));
  }

  Future<void> _save() async {
    // One at a time, or an older book could be the last one written.
    if (_saving) return _saveSoon();
    _saving = true;
    try {
      await _freeDocument();
      await _documents.write(_document, songsToJson(_book.value, _place.value));
    } on DocumentStoreException {
      _failures.add(const SongsException());
    } finally {
      _saving = false;
    }
  }

  Future<void> _freeDocument() async {
    if (!_unreadable) return;
    await _documents.setAside(_document);
    _unreadable = false;
  }
}

/// The songs on this device could not be read or written.
class SongsException implements Exception {
  /// Creates a [SongsException].
  const new();

  @override
  String toString() => 'SongsException';
}

/// [book] within its limits, in lists that nobody can change.
SongBook _fitBook(SongBook book) {
  final ids = {for (final song in book.songs) song.id};
  return SongBook(
    setName: _cut(book.setName, SongBook.maxNameLength),
    order: List.unmodifiable({...book.order}.where(ids.contains)),
    songs: List.unmodifiable([
      for (final song in book.songs)
        song.copyWith(
          name: _cut(song.name, SongBook.maxNameLength),
          parts: List.unmodifiable([
            for (final part in song.parts)
              part.copyWith(
                name: _cut(part.name, SongBook.maxPartNameLength),
                bars: part.bars.clamp(1, SongBook.maxBars),
                tracks: Set.unmodifiable(part.tracks),
              ),
          ]),
        ),
    ]),
  );
}

// As a text field counts them, so that a name it took is not cut here.
String _cut(String name, int length) => name.characters.take(length).toString();

PlayingPlace _fitPlace(PlayingPlace place, SongBook book) {
  if (place.songId == null) return PlayingPlace(page: place.page);
  if (book.song(place.songId) case final song?) {
    // A song has a part. Without this, one that has none would stop the app.
    final last = song.parts.isEmpty ? 0 : song.parts.length - 1;
    return place.atPart(place.part.clamp(0, last));
  }
  return PlayingPlace(songId: book.order.firstOrNull, page: place.page);
}

SongBook _named(SongBook book, Map<String, String> names) => book.copyWith(
  songs: List.unmodifiable([
    for (final song in book.songs)
      if (song.sessionId case final id? when names.containsKey(id))
        song.linkedTo(id, name: names[id]!)
      else
        song,
  ]),
);
