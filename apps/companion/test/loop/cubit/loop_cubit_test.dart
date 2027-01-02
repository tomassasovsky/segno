import 'package:bloc_test/bloc_test.dart';
import 'package:companion/loop/loop.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import '../loop_console.dart';

void main() {
  group(LoopCubit, () {
    late LoopConsole console;

    setUp(() => console = LoopConsole());

    LoopCubit build() => LoopCubit(console: console);

    /// Waits for what the console says, and then lets [act] work.
    Future<void> Function(LoopCubit) then(void Function(LoopCubit cubit) act) =>
        (cubit) async {
          await pumpEventQueue();
          act(cubit);
        };

    blocTest(
      'counts more bars in, with a step back',
      setUp: () => console.recording(countIn: 2),
      build: build,
      act: then((cubit) => cubit.setCountIn(4)),
      verify: (_) => expect(console.edited, const [
        (
          SetTakeStart(countIn: 4, onSound: false),
          SetTakeStart(countIn: 2, onSound: false),
        ),
      ]),
    );

    blocTest(
      'counting in starts recordings on the press again',
      setUp: () => console.recording(onSound: true),
      build: build,
      act: then((cubit) => cubit.setCountIn(1)),
      verify: (_) => expect(console.edited, const [
        (
          SetTakeStart(countIn: 1, onSound: false),
          SetTakeStart(countIn: 0, onSound: true),
        ),
      ]),
    );

    blocTest(
      'sets when the click is heard, with a step back',
      build: build,
      act: then((cubit) => cubit.setClickMode(ClickMode.off)),
      verify: (_) => expect(console.edited, const [
        (SetClickMode(ClickMode.off), SetClickMode(ClickMode.rec)),
      ]),
    );

    blocTest(
      'sends nothing for what is set already',
      build: build,
      act: then(
        (cubit) => cubit
          ..setCountIn(0)
          ..setClickMode(ClickMode.rec),
      ),
      verify: (_) => expect(console.edited, isEmpty),
    );

    blocTest(
      'turns the level and the pan of the click, each as one step to undo',
      build: build,
      act: then(
        (cubit) => cubit
          ..turnClickLevel(.5)
          ..turnClickLevel(.25)
          ..turnClickPan(-1)
          ..released(),
      ),
      verify: (_) {
        final [level, pan] = console.holds;
        expect(level.back, const SetClickLevel(1));
        expect(level.turned, const [SetClickLevel(.5), SetClickLevel(.25)]);
        expect(pan.back, const SetClickPan(0));
        expect(pan.turned, const [SetClickPan(-1)]);
        expect(console.holds.every((hold) => hold.released), isTrue);
      },
    );

    blocTest(
      'does nothing before the console says how loops record',
      setUp: () => console = LoopConsole.silent(),
      build: build,
      act: then(
        (cubit) => cubit
          ..setCountIn(1)
          ..turnClickLevel(1)
          ..turnClickPan(0)
          ..setClickMode(ClickMode.off),
      ),
      verify: (cubit) {
        expect(cubit.state, const LoopState());
        expect(console.edited, isEmpty);
        expect(console.holds, isEmpty);
      },
    );
  });
}
