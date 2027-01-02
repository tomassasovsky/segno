import 'package:bloc_test/bloc_test.dart';
import 'package:companion/words/words.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../playing/playing_songs.dart';
import '../words_songs.dart';

/// Lets everything that was said arrive.
Future<void> settle() => pumpEventQueue();

void main() {
  group(WordsCubit, () {
    late WordsConsole console;
    late SongsRepository songs;

    setUp(() async {
      console = WordsConsole();
      songs = await songsWith(
        book: lanternsBook,
        place: const PlayingPlace(songId: 'lanterns'),
      );
    });

    WordsCubit build() => WordsCubit(console: console, songs: songs);

    /// Goes [bars] further, and lets the cubit see it.
    Future<void> pass(num bars) async {
      console
        ..pass(bars)
        ..clock.anchor(console.clock.loop);
      await settle();
    }

    Future<PlayingPlace> kept() => songs.place.first;

    blocTest(
      'waits with the first part, and knows the song after it',
      build: build,
      act: (_) => settle(),
      verify: (cubit) {
        final state = cubit.state;
        expect(state.song, lanterns);
        expect(state.nextSong?.name, 'Night Bus');
        expect(state.place, const WordsPlace(barsLeft: 4));
        expect([state.isByHand, state.canStart], [false, true]);
        expect(state.notices, isEmpty);
      },
    );

    blocTest(
      'has nothing to sing without a song',
      setUp: () async => songs = await songsWith(book: const SongBook()),
      build: build,
      act: (cubit) async {
        await settle();
        // The keys reach it all the same.
        cubit
          ..start()
          ..next()
          ..toggleStay()
          ..stop();
      },
      verify: (cubit) {
        expect([cubit.state.isReady, cubit.state.song], [true, null]);
        expect(console.sent, isEmpty);
      },
    );

    group('start', () {
      blocTest(
        'goes with the loops that run, and keeps the part it comes to',
        build: build,
        act: (cubit) async {
          await settle();
          cubit.start();
          await pass(5);
        },
        verify: (cubit) async {
          expect(console.sent, isEmpty);
          expect(cubit.state.place.part, 1);
          expect((await kept()).part, 1);
        },
      );

      blocTest(
        'goes on by itself, without news of the console',
        build: build,
        act: (cubit) async {
          await settle();
          console.pass(3.9999);
          cubit.start();
          console.pass(.0002);
          await Future<void>.delayed(const Duration(milliseconds: 30));
        },
        verify: (cubit) => expect(cubit.state.place.barsLeft, 4),
      );

      blocTest(
        'starts the loops that stand still, and waits for them',
        setUp: () => console.halt(),
        build: build,
        act: (cubit) async {
          await settle();
          cubit.start();
          await settle();
          expect(cubit.state.place.isOn, isTrue);
          console
            ..transport()
            ..run();
          await settle();
          await pass(4.5);
        },
        verify: (cubit) {
          expect(console.sent, const [Play()]);
          expect(cubit.state.place.part, 1);
        },
      );

      blocTest(
        'does not start when the console refuses to play',
        setUp: () => console
          ..halt()
          ..answer = (_) =>
              const CommandAnswer.refused(CommandReason.sessionBusy),
        build: build,
        act: (cubit) async {
          await settle();
          cubit.goTo(2);
          await settle();
        },
        verify: (cubit) =>
            expect(cubit.state.place, const WordsPlace(part: 2, barsLeft: 8)),
      );

      blocTest(
        'does nothing while the console cannot play',
        setUp: () => console
          ..halt()
          ..transport(playing: false, canPlay: false),
        build: build,
        act: (cubit) async {
          await settle();
          cubit.start();
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.canStart, isFalse);
          expect(cubit.state.place.isOn, isFalse);
          expect(console.sent, isEmpty);
        },
      );
    });

    group('while the words are on', () {
      Future<void> begin(WordsCubit cubit) async {
        await settle();
        cubit.start();
        await pass(5);
      }

      blocTest(
        'holds the part while the loops are stopped by foot',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          console.halt();
          await pass(40);
        },
        verify: (cubit) => expect(
          cubit.state.place,
          const WordsPlace(part: 1, isOn: true, barsLeft: 8),
        ),
      );

      blocTest(
        'goes to the next part at the bar line',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          await pass(.5);
          cubit.next();
          expect(cubit.state.place.goingTo, 2);
          expect(cubit.state.isSoon, isTrue);
          await pass(.6);
        },
        verify: (cubit) => expect(cubit.state.place.part, 2),
      );

      blocTest(
        'repeats a part until it is told to go on',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          cubit.toggleStay();
          await pass(14.5);
          expect(cubit.state.place.part, 1);
          expect(cubit.state.isSoon, isFalse);
          cubit.toggleStay();
          await pass(.5);
        },
        verify: (cubit) => expect(cubit.state.place.part, 2),
      );

      blocTest(
        'stops the words and not the loops, back at the beginning',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          cubit.stop();
          await settle();
        },
        verify: (cubit) async {
          expect(cubit.state.place, const WordsPlace(barsLeft: 4));
          expect((await kept()).part, 0);
          expect(console.sent, isEmpty);
        },
      );

      blocTest(
        'starts over with the next song',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          await songs.setPlace((place) => place.atSong('bus'));
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.song?.name, 'Night Bus');
          expect(cubit.state.place, const WordsPlace(barsLeft: 8));
        },
      );

      blocTest(
        'starts over when the console opens another session',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          console.clock.epoch = (boot: 'a', revision: 2);
          await pass(0);
        },
        verify: (cubit) =>
            expect(cubit.state.place, const WordsPlace(barsLeft: 4)),
      );

      blocTest(
        'sings what was just written, in the same place',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          await songs.change(
            (book) => book.withSong(
              lanterns.withPart(1, lanterns.parts[1].copyWith(words: 'la')),
            ),
          );
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.part.lines, ['la']);
          expect([cubit.state.place.part, cubit.state.place.barsLeft], [1, 7]);
        },
      );

      blocTest(
        'runs on when the link is lost, and goes on after it is back',
        build: build,
        act: (cubit) async {
          await begin(cubit);
          console.link(ConsoleLinkStatus.quiet);
          await settle();
          expect(cubit.state.notices, [WordsNotice.runsOn]);
          console.link(ConsoleLinkStatus.lost);
          await pass(8);
          expect(cubit.state.notices, [WordsNotice.off, WordsNotice.runsOn]);
          expect(cubit.state.place.part, 2);
          console
            ..link(ConsoleLinkStatus.online)
            // It says a loop that is at bar 13 of the song, 2 ms further.
            ..clock.anchor(
              LoopAnchor(
                at: console.clock.now,
                position: .25025,
                lapMicros: 4 * WordsConsole.bar,
              ),
            );
          await settle();
        },
        verify: (cubit) {
          expect(cubit.state.notices, isEmpty);
          expect([cubit.state.place.part, cubit.state.place.barsLeft], [2, 7]);
        },
      );
    });

    group('by hand', () {
      for (final (why, change) in <(String, void Function(WordsConsole))>[
        ('the loops have no bars', (console) => console.transport(loopBars: 0)),
        (
          'the tracks have loops of their own',
          (console) => console.say(StateKeys.rig, _rig(LooperMode.free)),
        ),
        (
          'the tracks play one after the other',
          (console) => console.say(StateKeys.rig, _rig(LooperMode.song)),
        ),
      ]) {
        blocTest(
          'goes to the next part at once when $why',
          setUp: () => change(console),
          build: build,
          act: (cubit) async {
            await settle();
            cubit.next();
            await pass(20);
          },
          verify: (cubit) async {
            expect(cubit.state.notices, [WordsNotice.noBars]);
            expect(cubit.state.place.part, 1);
            expect((await kept()).part, 1);
            expect(console.sent, isEmpty);
          },
        );
      }

      blocTest(
        'works with no console ever paired, up to the last part',
        setUp: () => console = WordsConsole()
          ..clock.loop = null
          ..state = const ConsoleState(),
        build: build,
        act: (cubit) async {
          await settle();
          for (var tap = 0; tap < 9; tap++) {
            cubit.next();
          }
          await settle();
        },
        verify: (cubit) async {
          expect(cubit.state.isByHand, isTrue);
          expect(cubit.state.place.part, 7);
          expect((await kept()).part, 7);
          expect(cubit.state.notices, [WordsNotice.off]);
        },
      );
    });

    group('what comes next', () {
      blocTest(
        'goes by what sounds now, and not by what the part says',
        // The feet have the keys out already, and the drums in.
        setUp: () => console.play({0, 1, 2, 5}),
        build: build,
        act: (cubit) async {
          await settle();
          cubit.start();
          await pass(5);
        },
        verify: (cubit) {
          expect(cubit.state.comingIn, [3, 4]);
          expect(cubit.state.goingOut, [5]);
        },
      );

      blocTest(
        'goes by the part while nobody says what sounds',
        setUp: () => console
          ..play({0})
          ..state = const ConsoleState(link: ConsoleLinkStatus.lost),
        build: build,
        act: (cubit) async {
          await settle();
          cubit.start();
          await pass(5);
        },
        verify: (cubit) {
          expect(cubit.state.comingIn, [0, 4]);
          expect(cubit.state.goingOut, [5]);
        },
      );

      blocTest(
        'is nothing in the last part',
        build: build,
        act: (cubit) async {
          await settle();
          cubit.goTo(7);
          await pass(1);
        },
        verify: (cubit) {
          expect(cubit.state.nextPart, isNull);
          expect(cubit.state.comingIn, isEmpty);
          expect(cubit.state.goingOut, isEmpty);
        },
      );
    });

    blocTest(
      'makes the words larger and smaller within limits',
      build: build,
      act: (cubit) async {
        await settle();
        for (var tap = 0; tap < 9; tap++) {
          cubit.bigger();
        }
        expect(cubit.state.size, WordsState.maxSize);
        for (var tap = 0; tap < 9; tap++) {
          cubit.smaller();
        }
      },
      verify: (cubit) => expect(cubit.state.size, WordsState.minSize),
    );
  });
}

RigInfo _rig(LooperMode mode) => RigInfo(
  running: true,
  starting: false,
  mode: mode,
  takeArmed: false,
  busy: false,
  trackCount: 8,
);
