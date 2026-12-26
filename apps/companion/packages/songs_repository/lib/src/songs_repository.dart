// The clients are what a later part of SEG-295 works with.
// ignore_for_file: avoid_unused_constructor_parameters

import 'package:document_store_client/document_store_client.dart';
import 'package:songs_repository/src/song_book.dart';

/// Keeps the songs and the set, and where the player is in them.
///
/// Both live on this device only. The console is told nothing of them.
class SongsRepository {
  /// Creates a [SongsRepository].
  new({required DocumentStore documents});

  // The document comes with a later part of SEG-295. Until then the book is
  // empty and keeps nothing.

  /// The songs now, and again after each change.
  Stream<SongBook> get book => Stream.value(const SongBook());

  /// Reads the songs and the place, once, before anything else.
  ///
  /// Throws: a [SongsException] when the songs cannot be read. They are set
  /// aside then, and the book starts empty.
  Future<void> load() async {}

  /// Puts what [edit] makes of the book in its place, as one step to [undo].
  Future<void> change(SongBook Function(SongBook book) edit) async {}

  /// Takes the last [change] back. It does nothing without one.
  Future<void> undo() async {}

  /// Whether [undo] has a change to take back, now and again at each change.
  Stream<bool> get canUndo => Stream.value(false);

  /// The place now, and again after each change.
  Stream<PlayingPlace> get place => Stream.value(const PlayingPlace());

  /// Moves the player to what [move] makes of the place. A killed app opens
  /// there again.
  Future<void> setPlace(PlayingPlace Function(PlayingPlace place) move) async {}
}

/// The songs on this device could not be read.
class SongsException implements Exception {
  /// Creates a [SongsException].
  const new();

  @override
  String toString() => 'SongsException';
}
