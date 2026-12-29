import 'dart:async';
import 'dart:convert';

import 'package:document_store_client/document_store_client.dart';
import 'package:document_store_client/testing.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:songs_repository/songs_repository.dart';

class _MockDocumentStore extends Mock implements DocumentStore;

const _verse = SongPart(name: 'Verse', bars: 8, tracks: {2, 0}, words: 'Hold');
const _chorus = SongPart(name: 'Chorus', bars: 4);

const _lanterns = Song(
  id: 'song-1',
  name: 'Paper Lanterns',
  bpm: 96.5,
  sessionId: 's-20261226-101500',
  sessionName: 'Lanterns live',
  parts: [_verse, _chorus],
);
const _tides = Song(id: 'song-2', name: 'Tides', parts: [_chorus]);

const _friday = SongBook(
  setName: 'Friday',
  order: ['song-2', 'song-1'],
  songs: [_lanterns, _tides],
);

/// Longer than a change waits to be kept.
const _aWhile = Duration(seconds: 1);

/// What a new start of the app reads in [documents].
({SongBook book, PlayingPlace place}) _restarted(
  FakeAsync async,
  FakeDocumentStore documents,
) {
  final songs = SongsRepository(documents: documents);
  unawaited(songs.load());
  return (book: _now(async, songs.book), place: _now(async, songs.place));
}

T _now<T>(FakeAsync async, Stream<T> stream) {
  late T value;
  final subscription = stream.listen((next) => value = next);
  async.flushMicrotasks();
  unawaited(subscription.cancel());
  return value;
}

void main() {
  group(SongsRepository, () {
    late FakeDocumentStore documents;
    late SongsRepository songs;

    setUp(() {
      documents = FakeDocumentStore();
      songs = SongsRepository(documents: documents);
    });

    void change(FakeAsync async, SongBook Function(SongBook book) edit) {
      unawaited(songs.change(edit));
      async.flushMicrotasks();
    }

    void setPlace(
      FakeAsync async,
      PlayingPlace Function(PlayingPlace place) move,
    ) {
      unawaited(songs.setPlace(move));
      async.flushMicrotasks();
    }

    group('load', () {
      test('starts empty on a new device and writes nothing', () {
        fakeAsync((async) {
          unawaited(songs.load());
          async.elapse(_aWhile);

          expect(_now(async, songs.book), const SongBook());
          expect(_now(async, songs.place), const PlayingPlace());
          expect(documents.documents, isEmpty);
        });
      });

      test('brings back the book and the place of the last time', () {
        fakeAsync((async) {
          const place = PlayingPlace(songId: 'song-1', part: 1, page: 'words');
          change(async, (_) => _friday);
          setPlace(async, (_) => place);
          async.elapse(_aWhile);

          final restarted = _restarted(async, documents);

          expect(restarted.book, _friday);
          expect(restarted.place, place);
        });
      });

      for (final (what, text) in [
        ('is not JSON', '{"version":1,"songs":['),
        ('has another version', '{"version":2}'),
        (
          'has a song without a name',
          '{"version":1,"setName":"","order":[],"place":{"part":0},'
              '"songs":[{"id":"song-1","parts":[]}]}',
        ),
      ]) {
        test('sets a document aside that $what, reports it and '
            'starts empty', () async {
          documents.documents['songs'] = text;

          await expectLater(songs.load(), throwsA(isA<SongsException>()));

          expect(await songs.book.first, const SongBook());
          expect(documents.aside, {'songs': text});
          expect(documents.documents, isEmpty);
        });
      }

      test('keeps new songs beside a document that was set aside', () {
        fakeAsync((async) {
          documents.documents['songs'] = 'broken';
          change(async, (_) => _friday);
          async.elapse(_aWhile);

          expect(documents.aside, {'songs': 'broken'});
          expect(_restarted(async, documents).book, _friday);
          // The one who loads is told, also after a change came first.
          expect(songs.load(), throwsA(isA<SongsException>()));
          async.flushMicrotasks();
        });
      });

      test('opens the first song of the set when the place names one that '
          'is gone', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          setPlace(
            async,
            (_) => const PlayingPlace(songId: 'song-1', part: 1, page: 'mix'),
          );
          async.elapse(_aWhile);
          final json =
              jsonDecode(documents.documents['songs']!) as Map<String, Object?>;
          (json['place']! as Map<String, Object?>)['songId'] = 'song-9';
          documents.documents['songs'] = jsonEncode(json);

          expect(
            _restarted(async, documents).place,
            const PlayingPlace(songId: 'song-2', page: 'mix'),
          );
        });
      });
    });

    group('change', () {
      test('tells the listeners at once', () {
        fakeAsync((async) {
          final books = <SongBook>[];
          songs.book.listen(books.add);

          change(async, (_) => _friday);

          expect(books, [const SongBook(), _friday]);
        });
      });

      test('does not tell an older book after a newer change', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          final books = <SongBook>[];
          songs.book.listen(books.add);
          async.flushMicrotasks();

          unawaited(songs.change((book) => book.copyWith(setName: 'One')));
          unawaited(songs.change((book) => book.copyWith(setName: 'Two')));
          async.flushMicrotasks();

          expect(books.map((book) => book.setName).toSet(), {
            _friday.setName,
            'Two',
          });
        });
      });

      test('that comes before the songs are read is made in them', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          async.elapse(_aWhile);

          songs = SongsRepository(documents: documents);
          change(async, (book) => book.copyWith(setName: 'Saturday'));

          expect(
            _now(async, songs.book),
            _friday.copyWith(setName: 'Saturday'),
          );
        });
      });

      test('is kept 250 ms after the last one', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          async.elapse(const Duration(milliseconds: 249));
          change(async, (book) => book.copyWith(setName: 'Saturday'));
          async.elapse(const Duration(milliseconds: 249));
          expect(documents.documents, isEmpty);

          async.elapse(const Duration(milliseconds: 1));

          expect(_restarted(async, documents).book.setName, 'Saturday');
        });
      });

      test('cuts names and bars to their limits', () {
        fakeAsync((async) {
          final family = '👨‍👩‍👧' * 40;
          change(
            async,
            (_) => SongBook(
              setName: 'x' * 40,
              songs: [
                Song(
                  id: 'song-1',
                  name: family,
                  parts: [
                    SongPart(name: 'y' * 20, bars: 0),
                    const SongPart(name: 'Long', bars: 33),
                  ],
                ),
              ],
            ),
          );

          final book = _now(async, songs.book);
          final [first, last] = book.songs.single.parts;
          expect(book.setName, 'x' * 32);
          expect(book.songs.single.name, '👨‍👩‍👧' * 32);
          expect(first.name, 'y' * 14);
          expect(first.bars, 1);
          expect(last.bars, 32);
        });
      });

      test('keeps each song of the set once, and only those there are', () {
        fakeAsync((async) {
          change(
            async,
            (_) => _friday.copyWith(order: ['song-1', 'song-9', 'song-1']),
          );

          expect(_now(async, songs.book).order, ['song-1']);
        });
      });

      test('that removes the song or the part of the place moves it', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          setPlace(async, (place) => place.atSong('song-1').atPart(1));

          change(async, (book) => book.withSong(_lanterns.withoutPart(1)));
          expect(
            _now(async, songs.place),
            const PlayingPlace(songId: 'song-1'),
          );

          change(async, (book) => book.withoutSong('song-1'));
          expect(
            _now(async, songs.place),
            const PlayingPlace(songId: 'song-2'),
          );

          change(async, (book) => book.withoutSong('song-2'));
          expect(_now(async, songs.place), const PlayingPlace());
        });
      });
    });

    group('undo', () {
      test('takes one change back at a time and keeps the result', () {
        fakeAsync((async) {
          final canUndo = <bool>[];
          songs.canUndo.listen(canUndo.add);
          change(async, (_) => _friday);
          change(async, (book) => book.copyWith(setName: 'Saturday'));

          unawaited(songs.undo());
          expect(_now(async, songs.book), _friday);
          async.elapse(_aWhile);
          expect(_restarted(async, documents).book, _friday);

          unawaited(songs.undo());
          unawaited(songs.undo());
          expect(_now(async, songs.book), const SongBook());
          expect(canUndo, [false, true, false]);
        });
      });

      test('has no step for a change that changes nothing', () {
        fakeAsync((async) {
          change(async, (book) => book.copyWith());
          async.elapse(_aWhile);

          expect(_now(async, songs.canUndo), isFalse);
          expect(documents.documents, isEmpty);
        });
      });

      test('goes back 40 changes', () {
        fakeAsync((async) {
          for (var step = 0; step <= 41; step++) {
            change(async, (book) => book.copyWith(setName: 'Set $step'));
          }
          for (var step = 0; step < 50; step++) {
            unawaited(songs.undo());
          }

          expect(_now(async, songs.book).setName, 'Set 1');
          expect(_now(async, songs.canUndo), isFalse);
        });
      });
    });

    group('keepSessionNames', () {
      test('renames the session of its songs, with no step to undo', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          change(async, (book) => book.copyWith(setName: 'Saturday'));

          unawaited(
            songs.keepSessionNames({
              's-20261226-101500': 'Lanterns new',
              's-20261226-120000': 'Other',
            }),
          );
          async.elapse(_aWhile);

          final kept = _restarted(async, documents).book;
          expect(kept.song('song-1')!.sessionName, 'Lanterns new');
          expect(kept.song('song-2'), _tides);

          unawaited(songs.undo());
          final undone = _now(async, songs.book);
          expect(undone.setName, 'Friday');
          expect(undone.song('song-1')!.sessionName, 'Lanterns new');
        });
      });

      test('writes nothing when the names are the same, also as the '
          'first call', () {
        fakeAsync((async) {
          unawaited(songs.keepSessionNames({'s-20261226-101500': 'Other'}));
          async.elapse(_aWhile);

          expect(documents.documents, isEmpty);
        });
      });
    });

    group('setPlace', () {
      test('keeps the part inside the song and is no step to undo', () {
        fakeAsync((async) {
          change(async, (_) => _friday);
          unawaited(songs.undo());
          change(async, (_) => _friday);
          unawaited(songs.undo());
          setPlace(async, (place) => place.onPage('mix').atPart(3));
          expect(_now(async, songs.place), const PlayingPlace(page: 'mix'));

          change(async, (_) => _friday);
          setPlace(async, (place) => place.atSong('song-1').atPart(9));
          expect(
            _now(async, songs.place),
            const PlayingPlace(songId: 'song-1', part: 1, page: 'mix'),
          );

          unawaited(songs.undo());
          expect(_now(async, songs.book), const SongBook());
        });
      });

      test('has no part in a song that has none', () {
        fakeAsync((async) {
          change(
            async,
            (_) => const SongBook(
              songs: [Song(id: 'song-1', name: 'Empty', parts: [])],
            ),
          );
          setPlace(async, (place) => place.atSong('song-1').atPart(1));

          expect(
            _now(async, songs.place),
            const PlayingPlace(songId: 'song-1'),
          );
        });
      });

      test('writes nothing when the place stays', () {
        fakeAsync((async) {
          setPlace(async, (place) => place);
          async.elapse(_aWhile);

          expect(documents.documents, isEmpty);
        });
      });
    });

    group('with a device that refuses', () {
      late _MockDocumentStore refusing;

      setUp(() {
        refusing = _MockDocumentStore();
        songs = SongsRepository(documents: refusing);
        when(() => refusing.read('songs')).thenAnswer((_) async => null);
      });

      test('reports a write that failed and tries again at the next '
          'change', () {
        fakeAsync((async) {
          final failures = <SongsException>[];
          songs.failures.listen(failures.add);
          when(() => refusing.write('songs', any()))
              .thenThrow(const DocumentStoreException('songs'));

          change(async, (_) => _friday);
          async.elapse(_aWhile);
          expect(failures, hasLength(1));
          expect(_now(async, songs.book), _friday);

          when(() => refusing.write('songs', any())).thenAnswer((_) async {});
          change(async, (book) => book.copyWith(setName: 'Saturday'));
          async.elapse(_aWhile);
          expect(failures, hasLength(1));
          final written =
              verify(() => refusing.write('songs', captureAny())).captured.last
                  as Map<String, Object?>;
          expect(written['setName'], 'Saturday');
        });
      });

      test('never writes over a broken document it could not set aside', () {
        fakeAsync((async) {
          when(() => refusing.read('songs'))
              .thenThrow(const DocumentStoreException('songs'));
          when(() => refusing.setAside('songs'))
              .thenThrow(const DocumentStoreException('songs'));
          when(() => refusing.write('songs', any())).thenAnswer((_) async {});

          change(async, (_) => _friday);
          async.elapse(_aWhile);
          verifyNever(() => refusing.write('songs', any()));

          when(() => refusing.setAside('songs')).thenAnswer((_) async {});
          change(async, (book) => book.copyWith(setName: 'Saturday'));
          async.elapse(_aWhile);
          verify(() => refusing.write('songs', any())).called(1);
        });
      });

      test('writes the newest book last when a write takes long', () {
        fakeAsync((async) {
          final slow = Completer<void>();
          final written = <Object?>[];
          when(() => refusing.write('songs', any())).thenAnswer((call) {
            final json = call.positionalArguments[1] as Map<String, Object?>;
            written.add(json['setName']);
            return slow.future;
          });

          change(async, (_) => _friday);
          async.elapse(_aWhile);
          change(async, (book) => book.copyWith(setName: 'Saturday'));
          async.elapse(_aWhile);
          expect(written, ['Friday']);

          slow.complete();
          async.elapse(_aWhile);
          expect(written, ['Friday', 'Saturday']);
        });
      });
    });
  });

  group(SongsException, () {
    test('has a name in the log', () {
      expect('${const SongsException()}', '$SongsException');
    });
  });
}
