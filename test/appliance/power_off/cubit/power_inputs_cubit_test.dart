import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:power_key_client/power_key_client.dart';
import 'package:segno/appliance/power_off/cubit/power_inputs_cubit.dart';

import '../../../helpers/helpers.dart';
import '../fake_power_key_source.dart';

void main() {
  group(PowerInputsCubit, () {
    late FakePowerKeySource keys;
    late FakePedalLink link;
    late PedalRepository pedal;

    setUp(() {
      keys = FakePowerKeySource();
      link = FakePedalLink();
      pedal = PedalRepository(link);
    });

    tearDown(() async {
      await keys.close();
      await pedal.dispose();
    });

    PowerInputsCubit build() => PowerInputsCubit(
      pedal: pedal,
      console: testConsoleServices(powerKey: keys),
    );

    test('starts with no press', () async {
      final cubit = build();
      expect(cubit.state, const PowerInputsState());
      await cubit.close();
    });

    blocTest<PowerInputsCubit, PowerInputsState>(
      'counts each power key press, two in a row included',
      build: build,
      act: (_) async {
        keys
          ..emitPress()
          ..emitPress();
        await pumpEventQueue();
      },
      expect: () => const [
        PowerInputsState(powerKeyPresses: 1),
        PowerInputsState(powerKeyPresses: 2),
      ],
    );

    blocTest<PowerInputsCubit, PowerInputsState>(
      'counts a footswitch press, and not its release, a turn or a jack',
      build: build,
      act: (_) async {
        link
          ..hello()
          ..press(PedalButton.recPlay, down: true)
          ..press(PedalButton.recPlay, down: false)
          ..turn(1)
          ..pressEncoder(down: true);
        await pumpEventQueue();
      },
      expect: () => const [PowerInputsState(pedalPresses: 1)],
    );

    blocTest<PowerInputsCubit, PowerInputsState>(
      'with neither a pedal nor a power button, nothing counts',
      build: PowerInputsCubit.new,
      act: (_) async {
        keys.emitPress();
        link
          ..hello()
          ..press(PedalButton.recPlay, down: true);
        await pumpEventQueue();
      },
      expect: () => <PowerInputsState>[],
    );

    blocTest<PowerInputsCubit, PowerInputsState>(
      'a console without a power button counts only the pedal',
      build: () =>
          PowerInputsCubit(pedal: pedal, console: testConsoleServices()),
      act: (_) async {
        keys.emitPress();
        link
          ..hello()
          ..press(PedalButton.stop, down: true);
        await pumpEventQueue();
      },
      expect: () => const [PowerInputsState(pedalPresses: 1)],
    );

    test('close stops following the pedal and the power button', () async {
      final presses = StreamController<void>.broadcast();
      addTearDown(presses.close);
      final events = StreamController<PedalEvent>.broadcast();
      addTearDown(events.close);
      final pedalWithEvents = _MockPedal();
      when(() => pedalWithEvents.events).thenAnswer((_) => events.stream);
      final cubit = PowerInputsCubit(
        pedal: pedalWithEvents,
        console: testConsoleServices(powerKey: _Presses(presses.stream)),
      );
      expect(presses.hasListener, isTrue);
      expect(events.hasListener, isTrue);
      await cubit.close();
      expect(presses.hasListener, isFalse);
      expect(events.hasListener, isFalse);
    });
  });
}

class _MockPedal extends Mock implements PedalRepository;

/// A power button whose presses come from [presses].
class _Presses implements PowerKeySource {
  new(this.presses);

  @override
  final Stream<void> presses;

  @override
  Future<void> close() async {}
}
