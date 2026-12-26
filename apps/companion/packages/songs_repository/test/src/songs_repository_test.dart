import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

SongBook _book({String words = 'Hold the light'}) => SongBook(
  setName: 'Friday',
  order: const ['song-1'],
  songs: [
    Song(
      id: 'song-1',
      name: 'Paper Lanterns',
      bpm: 96,
      parts: [
        SongPart(name: 'Verse', bars: 8, tracks: const {0, 2}, words: words),
      ],
    ),
  ],
);

void main() {
  group(SongBook, () {
    test('is another one when a word of one song differs', () {
      expect(_book(), _book());
      expect(_book(), isNot(_book(words: 'Hold the night')));
    });
  });

  group(PlayingPlace, () {
    test('is another one on another page', () {
      const place = PlayingPlace(songId: 'song-1', part: 2, page: 'mix');

      expect(
        const PlayingPlace(songId: 'song-1', part: 2, page: 'words'),
        isNot(place),
      );
    });
  });

  test('a failure to read the songs has a name in the log', () {
    expect('${const SongsException()}', 'SongsException');
  });

  group(SongsRepository, () {
    test('starts with an empty book and no song chosen', () async {
      final songs = SongsRepository(documents: FakeDocumentStore());
      await songs.load();

      expect(await songs.book.first, const SongBook());
      expect(await songs.place.first, const PlayingPlace());
    });

    test('changes nothing on this device for now', () async {
      final documents = FakeDocumentStore();
      final songs = SongsRepository(documents: documents);

      await songs.change((_) => _book());
      await songs.setPlace(
        (_) => const PlayingPlace(songId: 'song-1', part: 1),
      );
      await songs.undo();

      expect(await songs.canUndo.first, isFalse);
      expect(documents.documents, isEmpty);
    });
  });
}
