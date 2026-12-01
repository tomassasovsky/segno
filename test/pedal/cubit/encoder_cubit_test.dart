import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/pedal/cubit/encoder_cubit.dart';

void main() {
  group('EncoderCubit', () {
    late FakePedalLink link;
    late PedalRepository pedal;

    setUp(() {
      link = FakePedalLink();
      pedal = PedalRepository(link);
    });
    tearDown(() => pedal.dispose());

    test('starts with no gesture', () {
      expect(EncoderCubit(pedal: pedal).state, isNull);
    });

    blocTest<EncoderCubit, EncoderGesture?>(
      'numbers each turn and press, equal turns included',
      build: () => EncoderCubit(pedal: pedal),
      act: (_) async {
        link
          ..hello()
          ..turn(2)
          ..turn(2)
          ..pressEncoder(down: true)
          ..pressEncoder(down: false);
        await pumpEventQueue();
      },
      expect: () => const [
        EncoderGesture(serial: 1, delta: 2),
        EncoderGesture(serial: 2, delta: 2),
        EncoderGesture(serial: 3),
      ],
    );

    blocTest<EncoderCubit, EncoderGesture?>(
      'a zero turn, a release, a footswitch and a CTRL jack are no gesture',
      build: () => EncoderCubit(pedal: pedal),
      act: (_) async {
        final events = <PedalEvent>[];
        final subscription = pedal.events.listen(events.add);
        link
          ..hello()
          ..turn(0)
          ..pressEncoder(down: false)
          ..press(PedalButton.recPlay, down: true)
          ..press(PedalButton.recPlay, down: false)
          ..emit(
            const CtrlMessage(
              jack: PedalCtrlJack.ctrl1,
              kind: PedalCtrlKind.expression,
              value: 40,
            ),
          )
          ..turn(-1);
        await pumpEventQueue();
        await subscription.cancel();
        // The pedal did report them; the cubit made nothing of them.
        expect(events.whereType<ButtonPressed>(), hasLength(1));
        expect(events.whereType<CtrlChanged>(), hasLength(1));
      },
      expect: () => const [EncoderGesture(serial: 1, delta: -1)],
    );

    test('stops following the pedal once closed', () async {
      final cubit = EncoderCubit(pedal: pedal);
      await cubit.close();
      link
        ..hello()
        ..turn(1)
        ..pressEncoder(down: true);
      await pumpEventQueue();
      expect(cubit.state, isNull);
    });
  });
}
