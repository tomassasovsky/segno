import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/songs/songs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../playing/scripted_console.dart';
import '../planned_songs.dart';

/// Lets everything that was said arrive.
Future<void> settle() => pumpEventQueue();

void main() {
  group(SongsCubit, () {
    late ScriptedConsole console;
    late SongsRepository songs;

    setUp(() async {
      console = ScriptedConsole();
      songs = await plannedSongs();
    });

    SongsCubit build() => SongsCubit(songs: songs, console: console);

    /// What the repository has now, past the cubit.
    Future<SongBook> kept() => songs.book.first;

    /// Runs [act] once the songs are there, and lets it arrive. [then] is for
    /// what is done after that: the cubit is closed when `verify` runs.
    Future<void> Function(SongsCubit) after(
      void Function(SongsCubit cubit) act, {
      Future<void> Function(SongsCubit cubit)? then,
    }) => (cubit) async {
      await settle();
      act(cubit);
      await settle();
      await then?.call(cubit);
    };

    SongPart part(SongsCubit cubit) =>
        cubit.state.song!.parts[cubit.state.part];

    group('at its start', () {
      blocTest(
        'opens the song that is played, with no console ever there',
        setUp: () {
          console.state = const ConsoleState();
          return songs.setPlace((place) => place.atSong('Slow Tide'));
        },
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Slow Tide');
          expect(cubit.state.part, 0);
          expect(cubit.state.trackCount, 8);
          expect(cubit.state.trackName(0), isNull);
          expect(cubit.state.sessions, isNull);
        },
      );

      blocTest(
        'says that there are no songs only once they are read',
        setUp: () => songs = SongsRepository(documents: FakeDocumentStore()),
        build: build,
        act: (_) => settle(),
        expect: () => [const SongsState(isReady: true)],
      );

      blocTest(
        'starts empty when the songs cannot be read',
        setUp: () => songs = SongsRepository(
          documents: FakeDocumentStore()..documents['songs'] = 'broken',
        ),
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          expect(cubit.state.isReady, isTrue);
          expect(cubit.state.song, isNull);
        },
      );
    });

    group('with a console', () {
      const names = {
        's-20261120-200000': 'Paper Lanterns',
        's-20261121-200000': 'Night Bus',
      };

      blocTest(
        'names the tracks of the open session, and of no other',
        setUp: () => console
          ..rig()
          ..track(1, TrackState.playing)
          ..sessions(names, current: 's-20261120-200000'),
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          expect(cubit.state.trackName(1), 'Bass');
          expect(cubit.state.trackName(2), isNull);
        },
      );

      blocTest(
        'does not give the names of its tracks to another song',
        setUp: () => console
          ..rig()
          ..track(1, TrackState.playing)
          ..sessions(names, current: 's-20261120-200000'),
        build: build,
        act: after((cubit) => cubit.open('Night Bus')),
        verify: (cubit) => expect(cubit.state.trackName(1), isNull),
      );

      blocTest(
        'tells a session it does not have from one it has and from none',
        setUp: () => console.sessions(names),
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          bool isGone(String id) =>
              cubit.state.isSessionGone(cubit.state.book.song(id)!);
          expect(isGone('Paper Lanterns'), isFalse);
          expect(isGone('Slow Tide'), isTrue);
          expect(isGone('Salt and Copper'), isFalse);
        },
      );

      blocTest(
        'keeps the open song when a foot opens another session',
        setUp: () => console.sessions(names, current: 's-20261120-200000'),
        build: build,
        act: after((_) {
          console.sessions(names, current: 's-20261121-200000');
          unawaited(songs.setPlace((place) => place.atSong('Night Bus')));
        }),
        verify: (cubit) => expect(cubit.state.song?.name, 'Paper Lanterns'),
      );

      blocTest(
        'links the song to a session with its tempo, in one step',
        build: build,
        act: after(
          (cubit) => cubit
            ..open('Salt and Copper')
            ..linkTo(session('s9', 'Copper')),
          then: (cubit) async {
            expect(cubit.state.song?.sessionId, 's9');
            expect(cubit.state.song?.sessionName, 'Copper');
            expect(cubit.state.song?.bpm, 96);
            cubit.undo();
            await settle();
            expect(cubit.state.song, plannedBook.song('Salt and Copper'));
          },
        ),
      );

      blocTest(
        'unlinks the song and keeps its tempo',
        build: build,
        act: after((cubit) => cubit.linkTo(null)),
        verify: (cubit) {
          expect(cubit.state.song?.sessionId, isNull);
          expect(cubit.state.song?.bpm, 96);
        },
      );
    });

    group('typing', () {
      blocTest(
        'shows at once, and one go at a field is one step to undo',
        build: build,
        act: after(
          (cubit) => cubit
            ..type(SongField.name, 'P')
            ..type(SongField.name, 'Pa')
            ..type(SongField.name, 'Paper Moon'),
          then: (cubit) async {
            expect(cubit.state.song?.name, 'Paper Moon');
            expect((await kept()).songs.first.name, 'Paper Lanterns');
            cubit.commit();
            expect((await kept()).songs.first.name, 'Paper Moon');
            cubit.undo();
            await settle();
            expect(cubit.state.song?.name, 'Paper Lanterns');
          },
        ),
      );

      blocTest(
        'another field is another step',
        build: build,
        act: after(
          (cubit) => cubit
            ..type(SongField.partName, 'Opening')
            ..type(SongField.words, 'Hello')
            ..undo(),
        ),
        verify: (cubit) {
          expect(part(cubit).name, 'Opening');
          expect(part(cubit).words, isEmpty);
        },
      );

      blocTest(
        'undo takes back what is still being typed',
        setUp: () async =>
            songs = SongsRepository(documents: FakeDocumentStore()),
        build: build,
        act: after(
          (cubit) => cubit
            ..makeSong('New', verse: 'Verse', chorus: 'Chorus')
            ..type(SongField.words, 'Hello'),
          then: (cubit) async {
            expect(cubit.state.canUndo, isTrue);
            cubit.undo();
            await settle();
            expect(part(cubit).words, isEmpty);
            expect(cubit.state.song?.name, 'New');
          },
        ),
      );

      blocTest(
        'undo leaves the step before alone when nothing but a space was typed',
        build: build,
        act: after(
          (cubit) => cubit
            ..faster()
            ..type(SongField.name, 'Paper Lanterns ')
            ..undo(),
        ),
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Paper Lanterns');
          expect(cubit.state.song?.bpm, 97);
        },
      );

      blocTest(
        'an empty name becomes the one it is given, and words may be empty',
        build: build,
        act: after(
          (cubit) => cubit
            ..openPart(1)
            ..type(SongField.partName, '  ', orElse: 'Part')
            ..type(SongField.words, '')
            ..commit(),
        ),
        verify: (cubit) {
          expect(part(cubit).name, 'Part');
          expect(part(cubit).words, isEmpty);
        },
      );

      blocTest(
        'goes to the part it was typed in when the parts move',
        build: build,
        act: after(
          (cubit) => cubit
            ..type(SongField.partName, 'Opening')
            ..movePartLater(),
        ),
        verify: (cubit) {
          final names = cubit.state.song!.parts.map((part) => part.name);
          expect(names.take(2), ['Verse', 'Opening']);
          expect(cubit.state.part, 1);
        },
      );

      for (final (name, act, song, part) in [
        ('adds', (SongsCubit cubit) => cubit.addPart('Part 9'), null, 8),
        ('copies', (SongsCubit cubit) => cubit.copyPart(), null, 8),
        (
          'makes a song',
          (SongsCubit cubit) =>
              cubit.makeSong('Tin Roof', verse: 'Verse', chorus: 'Chorus'),
          'Tin Roof',
          0,
        ),
      ]) {
        blocTest(
          'that is still open when the player $name stays with the new one',
          build: build,
          act: after((cubit) {
            cubit
              ..openPart(7)
              ..type(SongField.words, 'Hello');
            act(cubit);
          }),
          verify: (cubit) {
            expect(cubit.state.song?.name, song ?? 'Paper Lanterns');
            expect(cubit.state.part, part);
          },
        );
      }

      blocTest(
        'is kept when the page goes',
        build: build,
        act: after((cubit) {
          cubit.type(SongField.words, 'Hello');
          unawaited(cubit.close());
        }),
        verify: (_) async =>
            expect((await kept()).songs.first.parts.first.words, 'Hello'),
      );
    });

    group('the set', () {
      blocTest(
        'gets a new song at its end, open here and on the other pages',
        build: build,
        act: after(
          (cubit) => cubit
            ..openPart(3)
            ..makeSong('Tin Roof', verse: 'Verse', chorus: 'Chorus'),
          then: (cubit) async {
            final song = cubit.state.song!;
            expect(cubit.state.book.inSet.last, song);
            expect(cubit.state.part, 0);
            expect(song.name, 'Tin Roof');
            expect(song.bpm, 100);
            expect(song.parts.map((part) => (part.name, part.bars)), [
              ('Verse', 4),
              ('Chorus', 4),
            ]);
            expect((await songs.place.first).songId, song.id);
            cubit.undo();
            await settle();
            expect(await kept(), plannedBook);
            expect(cubit.state.song?.name, 'Paper Lanterns');
          },
        ),
      );

      blocTest(
        'changes its order and its name',
        build: build,
        act: after(
          (cubit) => cubit
            ..moveInSet('Paper Lanterns', 2)
            ..renameSet('Saturday'),
        ),
        verify: (cubit) {
          expect(cubit.state.book.order, [
            'Night Bus',
            'Slow Tide',
            'Paper Lanterns',
            'Salt and Copper',
          ]);
          expect(cubit.state.book.setName, 'Saturday');
        },
      );

      blocTest(
        'takes a song in and lets one go, which stays on the device',
        build: build,
        act: after(
          (cubit) => cubit
            ..addToSet('Idea from Tuesday')
            ..takeOutOfSet('Night Bus'),
        ),
        verify: (cubit) {
          expect(cubit.state.book.order.last, 'Idea from Tuesday');
          expect(cubit.state.book.notInSet.map((song) => song.name), [
            'Night Bus',
          ]);
        },
      );

      blocTest(
        'opens another song when the open one is deleted',
        build: build,
        act: after(
          (cubit) => cubit
            ..open('Slow Tide')
            ..delete('Slow Tide'),
        ),
        verify: (cubit) {
          expect(cubit.state.book.song('Slow Tide'), isNull);
          expect(cubit.state.song?.name, 'Paper Lanterns');
        },
      );

      blocTest(
        'has no open song after the last one is deleted',
        setUp: () async => songs = await plannedSongs(
          book: SongBook(
            order: const ['Night Bus'],
            songs: [plannedBook.song('Night Bus')!],
          ),
        ),
        build: build,
        act: after((cubit) => cubit.delete('Night Bus')),
        verify: (cubit) => expect(cubit.state.song, isNull),
      );
    });

    group('the song', () {
      blocTest(
        'steps its tempo in whole beats, and starts at one without a tempo',
        setUp: () => songs.change(
          (book) => book.withSong(
            Song(id: 'none', name: 'None', parts: book.songs.first.parts),
          ),
        ),
        build: build,
        act: after(
          (cubit) => cubit
            ..slower()
            ..slower()
            ..faster(),
          then: (cubit) async {
            expect(cubit.state.song?.bpm, 95);
            cubit.open('none');
            expect(cubit.state.song?.bpm, isNull);
            cubit.faster();
            expect(cubit.state.song?.bpm, 100);
          },
        ),
      );

      blocTest(
        'switches a track in a part, and chooses that part',
        build: build,
        act: after(
          (cubit) => cubit
            ..switchTrack(1, 7)
            ..switchTrack(1, 0),
        ),
        verify: (cubit) {
          expect(cubit.state.part, 1);
          expect(part(cubit).tracks, {1, 2, 7});
        },
      );

      blocTest(
        'gets a part at the end, with the tracks of the one before',
        build: build,
        act: after((cubit) => cubit.addPart('Part 9')),
        verify: (cubit) {
          expect(cubit.state.part, 8);
          expect(
            part(cubit),
            const SongPart(name: 'Part 9', bars: 4, tracks: {2, 3}),
          );
        },
      );

      blocTest(
        'keeps a part between 1 and 32 bars',
        build: build,
        act: after(
          (cubit) {
            for (var i = 0; i < 40; i++) {
              cubit.longer();
            }
          },
          then: (cubit) async {
            expect(part(cubit).bars, 32);
            for (var i = 0; i < 40; i++) {
              cubit.shorter();
            }
            expect(part(cubit).bars, 1);
          },
        ),
      );

      blocTest(
        'copies a part after itself and moves with it',
        build: build,
        act: after(
          (cubit) => cubit
            ..openPart(5)
            ..copyPart()
            ..movePartEarlier()
            ..movePartEarlier(),
        ),
        verify: (cubit) {
          expect(cubit.state.part, 4);
          expect(part(cubit).name, 'Bridge');
          expect(
            cubit.state.song!.parts.map((part) => part.name).skip(4).take(3),
            ['Bridge', 'Chorus', 'Bridge'],
          );
        },
      );

      blocTest(
        'chooses the part before a removed one, and undo brings it back',
        build: build,
        act: after(
          (cubit) => cubit
            ..openPart(7)
            ..removePart(),
          then: (cubit) async {
            expect(cubit.state.part, 6);
            expect(cubit.state.song!.parts, hasLength(7));
            cubit.undo();
            await settle();
            expect(cubit.state.song, plannedBook.songs.first);
          },
        ),
      );

      blocTest(
        'stays at a part that is there when undo takes the last one away',
        build: build,
        act: after(
          (cubit) => cubit.addPart('Part 9'),
          then: (cubit) async {
            cubit.undo();
            await settle();
            expect(cubit.state.part, 7);
          },
        ),
      );
    });
  });
}
