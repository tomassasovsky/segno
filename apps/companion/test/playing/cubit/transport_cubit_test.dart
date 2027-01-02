import 'package:bloc_test/bloc_test.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../scripted_console.dart';

void main() {
  group(TransportCubit, () {
    late ScriptedConsole console;

    setUp(
      () => console = ScriptedConsole()
        ..rig()
        ..transport(),
    );

    TransportCubit build() => TransportCubit(console: console);

    group('playOrStop', () {
      blocTest(
        'stops the music while it plays',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.playOrStop();
        },
        verify: (_) => expect(console.sent, const [Stop()]),
      );

      blocTest(
        'starts the music when it stands still',
        setUp: () => console.transport(playing: false),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.playOrStop();
        },
        verify: (_) => expect(console.sent, const [Play()]),
      );

      for (final (hindrance, script) in <(PlayHindrance, void Function())>[
        (PlayHindrance.recording, () => console.transport(canStop: false)),
        (
          PlayHindrance.nothing,
          () => console.transport(playing: false, canPlay: false),
        ),
        (
          PlayHindrance.loading,
          () => console
            ..rig(busy: true)
            ..transport(playing: false, canPlay: false),
        ),
        (
          PlayHindrance.noSound,
          () => console
            ..rig(running: false)
            ..transport(playing: false, canPlay: false),
        ),
        (
          PlayHindrance.off,
          () =>
              console.state = const ConsoleState(link: ConsoleLinkStatus.lost),
        ),
      ]) {
        blocTest(
          'sends nothing and says why: $hindrance',
          setUp: script,
          build: build,
          act: (cubit) async {
            await pumpEventQueue();
            cubit.playOrStop();
          },
          verify: (cubit) {
            expect(cubit.state.hindrance, hindrance);
            expect(console.sent, isEmpty);
          },
        );
      }

      blocTest(
        'still sends while the console is quiet, which answers with why not',
        build: build,
        act: (cubit) async {
          console.link(ConsoleLinkStatus.quiet);
          await pumpEventQueue();
          cubit.playOrStop();
        },
        verify: (_) => expect(console.sent, const [Stop()]),
      );
    });

    group('the tempo', () {
      blocTest(
        'takes quick steps as one step to undo',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.faster();
          console.transport(bpm: 97);
          await pumpEventQueue();
          cubit.faster();
          expect(console.holds.single.released, isFalse);
        },
        wait: const Duration(milliseconds: 350),
        verify: (_) {
          final hold = console.holds.single;
          expect(hold.back, const SetTempo(96));
          expect(hold.turned, const [SetTempo(97), SetTempo(98)]);
          expect(hold.released, isTrue);
        },
      );

      blocTest(
        'steps from the whole number that shows',
        setUp: () => console.transport(bpm: 96.4),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          expect(cubit.state.tempo, 96);
          cubit.slower();
        },
        verify: (_) =>
            expect(console.holds.single.turned, const [SetTempo(95)]),
      );

      blocTest(
        'starts anew when a session opened under the finger',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.faster();
          console.holds.single.ended = true;
          cubit.faster();
        },
        verify: (_) {
          expect(console.holds, hasLength(2));
          expect(console.holds.first.released, isTrue);
        },
      );

      blocTest(
        'begins at 120 when there is none, which undo brings back',
        setUp: () => console.transport(bpm: 0),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          expect(cubit.state.tempo, isNull);
          cubit.faster();
        },
        verify: (_) {
          expect(console.holds.single.turned, const [SetTempo(120)]);
          expect(console.holds.single.back, const SetTempo(0));
        },
      );

      for (final (lock, script) in <(TempoLock, void Function())>[
        (TempoLock.loops, () => console.transport(tempoLocked: true)),
        (
          TempoLock.otherDevice,
          // The console says both then.
          () => console.transport(tempoLocked: true, externalClock: true),
        ),
      ]) {
        blocTest(
          'does not change while it is held: $lock',
          setUp: script,
          build: build,
          act: (cubit) async {
            await pumpEventQueue();
            cubit.faster();
          },
          verify: (cubit) {
            expect(cubit.state.tempoLock, lock);
            expect(console.holds, isEmpty);
          },
        );
      }
    });

    group('setTempo', () {
      blocTest(
        'sets what was typed, with a step back',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.setTempo(120.5);
        },
        verify: (_) =>
            expect(console.edited, const [(SetTempo(120.5), SetTempo(96))]),
      );

      blocTest(
        'first ends the go at the steps, which is a change of its own',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.faster();
          await cubit.setTempo(120);
        },
        verify: (_) {
          expect(console.holds.single.released, isTrue);
          expect(console.edited, hasLength(1));
        },
      );

      blocTest(
        'sends nothing for the tempo that there is',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.setTempo(96);
        },
        verify: (_) => expect(console.edited, isEmpty),
      );

      blocTest(
        'sends nothing while the loops hold it',
        setUp: () => console.transport(tempoLocked: true),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          await cubit.setTempo(120);
        },
        verify: (_) => expect(console.edited, isEmpty),
      );
    });

    group('clearTempo', () {
      late int cleared;
      setUp(() {
        cleared = 0;
        console.transport(signatureLocked: false);
      });

      Future<void> clear(TransportCubit cubit) async {
        await pumpEventQueue();
        await cubit.clearTempo(onCleared: () => cleared++);
      }

      blocTest(
        'takes the tempo away, with a step back, and says so',
        build: build,
        act: clear,
        verify: (_) {
          expect(console.edited, const [(SetTempo(0), SetTempo(96))]);
          expect(cleared, 1);
        },
      );

      blocTest(
        'says nothing when the console refuses',
        setUp: () =>
            console.answer = (_) =>
                const CommandAnswer.refused(CommandReason.locked),
        build: build,
        act: clear,
        verify: (_) => expect(cleared, 0),
      );

      for (final (why, script) in <(String, void Function())>[
        ('there is none', () => console.transport(bpm: 0)),
        ('the loops have it', () => console.transport()),
        (
          'another device sets it',
          () => console.transport(externalClock: true, signatureLocked: false),
        ),
      ]) {
        blocTest(
          'sends nothing when $why',
          setUp: script,
          build: build,
          act: clear,
          verify: (cubit) {
            expect(cubit.state.canClearTempo, isFalse);
            expect(console.edited, isEmpty);
          },
        );
      }
    });

    group('scaleBars', () {
      blocTest(
        'reads the loop as twice its bars, which half of them takes back',
        setUp: () => console.transport(canDouble: true),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          expect(cubit.state.canHalve, isFalse);
          expect(cubit.state.canDouble, isTrue);
          await cubit.scaleBars(twice: true);
        },
        verify: (_) => expect(console.edited, const [
          (ScaleLoopBars(twice: true), ScaleLoopBars(twice: false)),
        ]),
      );

      blocTest(
        'is not offered while no console is there',
        setUp: () => console
          ..transport(canHalve: true, canDouble: true)
          ..state = const ConsoleState(link: ConsoleLinkStatus.lost),
        build: build,
        act: (_) => pumpEventQueue(),
        verify: (cubit) {
          expect(cubit.state.canHalve, isFalse);
          expect(cubit.state.canDouble, isFalse);
        },
      );
    });

    group('setSignature', () {
      blocTest(
        'sets it, with a step back',
        setUp: () => console.transport(signatureLocked: false),
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.setSignature((7, 8));
        },
        verify: (_) => expect(console.edited, const [
          (
            SetSignature(numerator: 7, denominator: 8),
            SetSignature(numerator: 4, denominator: 4),
          ),
        ]),
      );

      blocTest(
        'sends nothing while the loops hold it',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit.setSignature((7, 8));
        },
        verify: (cubit) {
          expect(cubit.state.signatureLocked, isTrue);
          expect(console.edited, isEmpty);
        },
      );
    });

    group('tapTempo', () {
      /// Taps at each of [seconds].
      Future<void> tap(TransportCubit cubit, List<double> seconds) async {
        await pumpEventQueue();
        for (final at in seconds) {
          console.clock.now = (at * Duration.microsecondsPerSecond).round();
          cubit.tapTempo();
        }
      }

      blocTest(
        'does nothing before the third tap',
        build: build,
        act: (cubit) => tap(cubit, [0, .5]),
        verify: (_) => expect(console.holds, isEmpty),
      );

      blocTest(
        'sets the mean of the taps',
        build: build,
        act: (cubit) => tap(cubit, [0, .4, 1]),
        verify: (_) =>
            expect(console.holds.single.turned, const [SetTempo(120)]),
      );

      blocTest(
        'counts the last five taps',
        build: build,
        // The first gap would make it slower.
        act: (cubit) => tap(cubit, [0, 1.9, 2.4, 2.9, 3.4, 3.9]),
        verify: (_) =>
            expect(console.holds.single.turned.last, const SetTempo(120)),
      );

      blocTest(
        'starts a new count after a pause of more than two seconds',
        build: build,
        act: (cubit) => tap(cubit, [0, 1, 3.1, 3.6]),
        verify: (_) => expect(console.holds, isEmpty),
      );

      blocTest(
        'stays within what the console takes',
        build: build,
        act: (cubit) => tap(cubit, [0, .1, .2]),
        verify: (_) =>
            expect(console.holds.single.turned, const [SetTempo(300)]),
      );
    });

    group('undo', () {
      blocTest(
        'is there while the console has a step to take back',
        build: build,
        act: (cubit) async {
          console.steps(2);
          await pumpEventQueue();
          expect(cubit.state.canUndo, isTrue);
          console.steps(0);
          await pumpEventQueue();
        },
        verify: (cubit) => expect(cubit.state.canUndo, isFalse),
      );

      blocTest(
        'first ends the go at the tempo, which is the last change',
        build: build,
        act: (cubit) async {
          await pumpEventQueue();
          cubit
            ..faster()
            ..undo();
          expect(console.holds.single.released, isTrue);
          await pumpEventQueue();
        },
        verify: (_) => expect(console.undos, 1),
      );
    });

    blocTest(
      'tells one bar when the loop has no bars, or too many to tell apart',
      build: build,
      act: (cubit) async {
        for (final (bars, shown) in const [(0, 1), (1, 1), (16, 16), (17, 1)]) {
          console.transport(loopBars: bars);
          await pumpEventQueue();
          expect(cubit.state.bars, shown, reason: '$bars bars');
        }
      },
    );

    blocTest(
      'lets the tempo go when its page closes',
      build: build,
      act: (cubit) async {
        await pumpEventQueue();
        cubit.faster();
        await cubit.close();
      },
      verify: (_) => expect(console.holds.single.released, isTrue),
    );
  });
}
