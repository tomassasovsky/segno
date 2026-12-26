import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

const _verse = SongPart(name: 'Verse', bars: 8, tracks: {0, 2}, words: 'Hold');
const _chorus = SongPart(name: 'Chorus', bars: 4, tracks: {0, 1});
const _outro = SongPart(name: 'Outro', bars: 2);

Song _song(String id, {List<SongPart> parts = const [_verse]}) =>
    Song(id: id, name: 'Song $id', bpm: 96, parts: parts);

void main() {
  group(SongBook, () {
    final book = SongBook(
      setName: 'Friday',
      order: const ['c', 'a'],
      songs: [_song('a'), _song('b'), _song('c')],
    );

    test('lists the set in its order and the rest apart', () {
      expect(book.inSet, [_song('c'), _song('a')]);
      expect(book.notInSet, [_song('b')]);
    });

    test('finds a song by its id', () {
      expect(book.song('b'), _song('b'));
      expect(book.song('d'), isNull);
      expect(book.song(null), isNull);
    });

    test('has a free id, also after a song in the middle was removed', () {
      expect(const SongBook().freeSongId, 'song-1');
      expect(
        SongBook(songs: [_song('song-1'), _song('song-3')]).freeSongId,
        'song-4',
      );
    });

    test('puts a changed song where it was and a new one last', () {
      final changed = _song('b').copyWith(name: 'Tides');

      expect(book.withSong(changed).songs, [_song('a'), changed, _song('c')]);
      expect(book.withSong(_song('d')).songs.last, _song('d'));
      expect(book.withSong(_song('d')).order, book.order);
    });

    test('removes a song from the set too', () {
      final without = book.withoutSong('c');

      expect(without.songs, [_song('a'), _song('b')]);
      expect(without.order, ['a']);
    });

    test('moves a song in the set and adds one that was not in it', () {
      expect(book.withInSet('c', to: 1).order, ['a', 'c']);
      expect(book.withInSet('b').order, ['c', 'a', 'b']);
      expect(book.withInSet('b', to: 0).order, ['b', 'c', 'a']);
      expect(book.withInSet('c', to: 9).order, ['a', 'c']);
    });

    test('keeps everything else when the set is renamed', () {
      expect(
        book.copyWith(setName: 'Saturday'),
        SongBook(setName: 'Saturday', order: book.order, songs: book.songs),
      );
    });
  });

  group(Song, () {
    final song = _song('a', parts: const [_verse, _chorus, _outro]);

    test('keeps its session through a change, until it is unlinked', () {
      final linked = song.linkedTo('s-20261226-101500', name: 'Lanterns live');

      expect(linked.sessionId, 's-20261226-101500');
      expect(linked.sessionName, 'Lanterns live');
      expect(linked.name, song.name);
      expect(linked.copyWith(bpm: 100).sessionId, linked.sessionId);
      expect(linked.unlinked(), song);
    });

    test('replaces a part', () {
      expect(song.withPart(1, _outro).parts, [_verse, _outro, _outro]);
    });

    test('copies a part right after it', () {
      expect(song.withPartCopied(0).parts, [_verse, _verse, _chorus, _outro]);
    });

    test('moves a part earlier and later, and not past the ends', () {
      expect(song.withPartMoved(1, 0).parts, [_chorus, _verse, _outro]);
      expect(song.withPartMoved(0, 1).parts, [_chorus, _verse, _outro]);
      expect(song.withPartMoved(0, 9).parts, [_chorus, _outro, _verse]);
      expect(song.withPartMoved(0, -1).parts, song.parts);
    });

    test('removes a part, but not its last one', () {
      expect(song.withoutPart(1).parts, [_verse, _outro]);
      expect(_song('b').withoutPart(0), _song('b'));
    });
  });

  group(SongPart, () {
    test('switches a track in and out and leaves the others', () {
      expect(_verse.withTrackSwitched(1).tracks, {0, 1, 2});
      expect(_verse.withTrackSwitched(0).tracks, {2});
      expect(_verse.withTrackSwitched(1).withTrackSwitched(1), _verse);
    });

    test('changes its words and nothing else', () {
      expect(
        _verse.copyWith(words: 'Let go'),
        isNot(_verse.copyWith(words: 'Hold')),
      );
      expect(_verse.copyWith(words: 'Hold'), _verse);
    });
  });

  group(PlayingPlace, () {
    const place = PlayingPlace(songId: 'a', part: 2, page: 'mix');

    test('stays in its part on another page', () {
      expect(
        place.onPage('words'),
        const PlayingPlace(songId: 'a', part: 2, page: 'words'),
      );
    });

    test('goes to another part of the song', () {
      expect(
        place.atPart(1),
        const PlayingPlace(songId: 'a', part: 1, page: 'mix'),
      );
    });

    test('starts another song at its first part', () {
      expect(place.atSong('b'), const PlayingPlace(songId: 'b', page: 'mix'));
    });
  });
}
