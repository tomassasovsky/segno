import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:document_store_client/testing.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../helpers/helpers.dart';
import '../playing_songs.dart';
import '../scripted_console.dart';

/// Lets everything that was said arrive.
Future<void> settle() => pumpEventQueue();

void main() {
  group(PlayingCubit, () {
    late ScriptedConsole console;
    late SongsRepository songs;

    setUp(() async {
      console = ScriptedConsole()
        ..rig()
        ..transport()
        ..sessions(drawnSessions, current: 's1');
      songs = await songsWith();
    });

    PlayingCubit build() => PlayingCubit(console: console, songs: songs);

    /// The names around the player, which every test is about.
    List<String?> around(PlayingCubit cubit) => [
      cubit.state.previous?.name,
      cubit.state.song?.name,
      cubit.state.next?.name,
    ];

    group('at its start', () {
      blocTest(
        'is at the song and the part where the app was left',
        setUp: () async => songs = await songsWith(
          place: const PlayingPlace(songId: 'Reprise', part: 2),
        ),
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          expect(around(cubit), ['Paper Lanterns', 'Reprise', 'Night Bus']);
          expect(cubit.state.part, 2);
          expect(cubit.state.number, 2);
          expect(cubit.state.count, 4);
          expect(cubit.state.following, isTrue);
          expect(cubit.state.isElsewhere, isFalse);
        },
      );

      blocTest(
        'reads what an earlier run of the app kept',
        setUp: () {
          final documents = FakeDocumentStore();
          fakeAsync((async) {
            final before = SongsRepository(documents: documents);
            unawaited(before.change((_) => drawnBook));
            async.flushMicrotasks();
            unawaited(
              before.setPlace((place) => place.atSong('A cappella').atPart(1)),
            );
            // It keeps them a moment later.
            async.elapse(const Duration(milliseconds: 300));
          });
          songs = SongsRepository(documents: documents);
        },
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          expect(cubit.state.song?.name, 'A cappella');
          expect(cubit.state.part, 1);
        },
      );

      blocTest(
        'goes to the song of the open session when the console went on '
        'without it',
        setUp: () => console.sessions(drawnSessions, current: 's2'),
        build: build,
        act: (_) => settle(),
        verify: (cubit) => expect(cubit.state.song?.name, 'Night Bus'),
      );

      blocTest(
        'takes the first song of the set when none was chosen',
        setUp: () async {
          console.sessions(drawnSessions);
          songs = await songsWith(place: const PlayingPlace());
        },
        build: build,
        act: (_) => settle(),
        verify: (cubit) => expect(cubit.state.song?.name, 'Paper Lanterns'),
      );

      blocTest(
        'has no song, only the name of the session, without songs',
        setUp: () => songs = SongsRepository(documents: FakeDocumentStore()),
        build: build,
        act: (_) => settle(),
        verify: (cubit) {
          expect(cubit.state.song, isNull);
          expect(cubit.state.sessionName, 'Paper Lanterns');
          expect(cubit.state.isElsewhere, isFalse);
        },
      );

      blocTest(
        'goes on without songs that cannot be read',
        setUp: () => songs = SongsRepository(
          documents: FakeDocumentStore()..documents['songs'] = 'broken',
        ),
        build: build,
        act: (_) => settle(),
        errors: () => isEmpty,
        verify: (cubit) => expect(cubit.state.sessionName, 'Paper Lanterns'),
      );
    });

    group('when the console opens another session', () {
      blocTest(
        'moves to its song, at the first part',
        setUp: () async => songs = await songsWith(
          place: const PlayingPlace(songId: 'Paper Lanterns', part: 2),
        ),
        build: build,
        act: (_) async {
          await settle();
          console.sessions(drawnSessions, current: 's2');
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Night Bus');
          expect(cubit.state.part, 0);
          expect(cubit.state.following, isTrue);
        },
      );

      blocTest(
        'takes the next song of the set with it, before an earlier one',
        setUp: () async => songs = await songsWith(
          book: drawnBook.copyWith(
            order: const [
              'Paper Lanterns',
              'Night Bus',
              'Reprise',
              'Salt and Copper',
            ],
          ),
          place: const PlayingPlace(songId: 'Night Bus'),
        ),
        build: build,
        act: (_) async {
          await settle();
          console.sessions(drawnSessions, current: 's2');
          await settle();
          console.sessions(drawnSessions, current: 's1');
          await settle();
        },
        verify: (cubit) => expect(cubit.state.song?.name, 'Reprise'),
      );

      blocTest(
        'finds a song that is not in the set',
        build: build,
        act: (_) async {
          await settle();
          console.sessions(drawnSessions, current: 's3');
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Salt and Copper');
          expect(cubit.state.number, isNull);
          expect(cubit.state.next, isNull);
        },
      );

      blocTest(
        'stays, says so and offers the way back when no song has it',
        build: build,
        act: (_) async {
          await settle();
          console.sessions(drawnSessions, current: 's4');
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Paper Lanterns');
          expect(cubit.state.following, isFalse);
          expect(cubit.state.isElsewhere, isTrue);
          expect(cubit.state.sessionName, 'Blue Room');
          expect(cubit.state.offer, session('s1', 'Paper Lanterns'));
        },
      );

      blocTest(
        'keeps the name that a session has now',
        build: build,
        act: (_) async {
          await settle();
          console.sessions({
            ...drawnSessions,
            's1': 'Lanterns, live',
          }, current: 's1');
          await settle();
        },
        verify: (cubit) =>
            expect(cubit.state.song?.sessionName, 'Lanterns, live'),
      );
    });

    group('next', () {
      blocTest(
        'moves at once to a song with the same session, and sends nothing',
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Reprise');
          expect(cubit.state.following, isTrue);
          expect(console.sent, isEmpty);
        },
      );

      blocTest(
        'opens the session of the song and goes there with it',
        setUp: () async => songs = await songsWith(
          place: const PlayingPlace(songId: 'Reprise'),
        ),
        build: build,
        act: (cubit) async {
          await settle();
          cubit
            ..next()
            // A second tap before the answer.
            ..next();
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, const [OpenSession('s2')]);
          expect(cubit.state.song?.name, 'Night Bus');
        },
      );

      blocTest(
        'moves the words only when the song has no session',
        setUp: () async {
          console.sessions(drawnSessions, current: 's2');
          songs = await songsWith(
            place: const PlayingPlace(songId: 'Night Bus'),
          );
        },
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, isEmpty);
          expect(cubit.state.song?.name, 'A cappella');
          expect(cubit.state.following, isFalse);
          // The player chose it: nothing is wrong.
          expect(cubit.state.isElsewhere, isFalse);
          expect(cubit.state.offer, isNull);
        },
      );

      blocTest(
        'moves the words only when the console no longer has the session',
        setUp: () async {
          console.sessions({'s1': 'Paper Lanterns'}, current: 's1');
          songs = await songsWith(place: const PlayingPlace(songId: 'Reprise'));
        },
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, isEmpty);
          expect(cubit.state.song?.name, 'Night Bus');
          expect(cubit.state.offer, isNull);
        },
      );

      blocTest(
        'moves the words without a console, and stays there when it comes '
        'back as it was',
        setUp: () async => songs = await songsWith(
          place: const PlayingPlace(songId: 'Reprise'),
        ),
        build: build,
        act: (cubit) async {
          await settle();
          console.link(ConsoleLinkStatus.lost);
          await settle();
          cubit.next();
          await settle();
          expect(cubit.state.offer, isNull);
          console
            ..link(ConsoleLinkStatus.online)
            ..sessions(drawnSessions, current: 's1');
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, isEmpty);
          expect(cubit.state.song?.name, 'Night Bus');
          expect(cubit.state.offer, session('s2', 'Night Bus'));
        },
      );

      blocTest(
        'stays when the console refuses, without a question',
        setUp: () async {
          console.answer = (_) =>
              const CommandAnswer.refused(CommandReason.sessionBusy);
          songs = await songsWith(place: const PlayingPlace(songId: 'Reprise'));
        },
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Reprise');
          expect(cubit.state.question, isNull);
        },
      );
    });

    blocTest(
      'previous goes back in the set',
      setUp: () async =>
          songs = await songsWith(place: const PlayingPlace(songId: 'Reprise')),
      build: build,
      act: (cubit) async {
        await settle();
        cubit.previous();
        await settle();
      },
      verify: (cubit) =>
          expect(around(cubit), [null, 'Paper Lanterns', 'Reprise']),
    );

    group('a session that would end something', () {
      setUp(() async {
        console.answer = (command) =>
            command is OpenSession && !command.interrupt
            ? const CommandAnswer.refused(CommandReason.wouldInterrupt)
            : const CommandAnswer.ok();
        songs = await songsWith(place: const PlayingPlace(songId: 'Reprise'));
      });

      blocTest(
        'is a question first, and the song waits for the answer',
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
        },
        verify: (cubit) {
          expect(
            cubit.state.question,
            SessionQuestion(
              session: session('s2', 'Night Bus'),
              endsRecording: false,
              songId: 'Night Bus',
            ),
          );
          expect(cubit.state.song?.name, 'Reprise');
        },
      );

      blocTest(
        'opens after a yes',
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
          cubit.openAnyway();
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, const [
            OpenSession('s2'),
            OpenSession('s2', interrupt: true),
          ]);
          expect(cubit.state.question, isNull);
          expect(cubit.state.song?.name, 'Night Bus');
        },
      );

      blocTest(
        'does not open after a no, and is asked again the next time',
        build: build,
        act: (cubit) async {
          await settle();
          cubit.next();
          await settle();
          cubit.dropQuestion();
          expect(cubit.state.question, isNull);
          // Too late: there is no question any more.
          cubit
            ..openAnyway()
            ..next();
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, const [OpenSession('s2'), OpenSession('s2')]);
          expect(cubit.state.question, isNotNull);
          expect(cubit.state.song?.name, 'Reprise');
        },
      );

      for (final (what, record) in <(String, void Function())>[
        ('a take of the set', () => console.rig(takeArmed: true)),
        ('a first loop', () => console.track(3, TrackState.recording)),
        ('an overdub', () => console.track(3, TrackState.overdubbing)),
        (
          'a recording that waits for its first note',
          () => console.transport(playing: false),
        ),
      ]) {
        blocTest(
          'names the recording when there is $what',
          setUp: record,
          build: build,
          act: (cubit) async {
            await settle();
            cubit.next();
            await settle();
          },
          verify: (cubit) =>
              expect(cubit.state.question?.endsRecording, isTrue),
        );
      }
    });

    group('with the real repositories', () {
      late ConsoleRepository pretend;

      setUp(() async {
        pretend = pretendConsole();
        final online = pretend.states.firstWhere(
          (state) => state.link == ConsoleLinkStatus.online,
        );
        await pretend.connect(ConsoleAddress.pretend);
        await online;
        songs = await songsWith(
          book: SongBook(
            order: const ['Lanterns', 'Bus'],
            songs: [
              song('Lanterns', session: 's-20261120-200000'),
              song('Bus', session: 's-20261121-200000'),
            ],
          ),
          place: const PlayingPlace(songId: 'Lanterns'),
        );
      });

      tearDown(() => pretend.close());

      blocTest(
        'the next song asks, opens its session and is followed',
        build: () => PlayingCubit(console: pretend, songs: songs),
        act: (cubit) async {
          await settle();
          expect(cubit.state.following, isTrue);
          cubit.next();
          await settle();
          expect(cubit.state.question?.session.name, 'Night Bus');
          expect(cubit.state.question?.endsRecording, isFalse);
          cubit.openAnyway();
          await cubit.stream.firstWhere(
            (state) => state.following && state.song?.name == 'Bus',
          );
        },
        verify: (cubit) {
          expect(cubit.state.sessionName, 'Night Bus');
          expect(cubit.state.offer, isNull);
          expect(cubit.state.song?.sessionName, 'Night Bus');
        },
      );
    });

    group('the offer', () {
      setUp(() => console.sessions(drawnSessions));

      blocTest(
        'opens the session of the song on a console that started again',
        build: build,
        act: (cubit) async {
          await settle();
          expect(cubit.state.offer, session('s1', 'Paper Lanterns'));
          cubit.openOffer();
          await settle();
          console.sessions(drawnSessions, current: 's1');
          await settle();
        },
        verify: (cubit) {
          expect(console.sent, const [OpenSession('s1')]);
          expect(cubit.state.offer, isNull);
          expect(cubit.state.song?.name, 'Paper Lanterns');
        },
      );

      blocTest(
        'stays while the console is quiet for a moment',
        build: build,
        act: (_) async {
          await settle();
          console.link(ConsoleLinkStatus.quiet);
          await settle();
        },
        verify: (cubit) =>
            expect(cubit.state.offer, session('s1', 'Paper Lanterns')),
      );

      blocTest(
        'is not there while a session opens',
        build: build,
        act: (_) async {
          console.sessions(drawnSessions, status: SessionsStatus.working);
          await settle();
        },
        verify: (cubit) => expect(cubit.state.offer, isNull),
      );
    });
  });
}
