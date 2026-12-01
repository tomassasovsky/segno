import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/cubit/bluetooth_retired_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

class _MockSettings extends Mock implements SettingsRepository;

class _MockFacts extends Mock implements ConsoleFactsRepository;

void main() {
  late _MockSettings settings;
  late _MockFacts facts;

  setUp(() {
    settings = _MockSettings();
    facts = _MockFacts();
    when(settings.loadBluetoothRetiredNoticeShown)
        .thenAnswer((_) async => false);
    when(settings.saveBluetoothRetiredNoticeShown).thenAnswer((_) async {});
    when(facts.retiredBluetoothPairings).thenAnswer((_) async => 2);
  });

  BluetoothRetiredCubit build() =>
      BluetoothRetiredCubit(settings: settings, facts: facts);

  group('BluetoothRetiredCubit', () {
    test('starts with nothing to say', () {
      expect(build().state, const BluetoothRetiredState());
    });

    blocTest<BluetoothRetiredCubit, BluetoothRetiredState>(
      'load says how many pairings remain',
      build: build,
      act: (cubit) => cubit.load(),
      expect: () => [const BluetoothRetiredState(count: 2)],
    );

    blocTest<BluetoothRetiredCubit, BluetoothRetiredState>(
      'load stays quiet once the notice was shown',
      setUp: () =>
          when(settings.loadBluetoothRetiredNoticeShown)
              .thenAnswer((_) async => true),
      build: build,
      act: (cubit) => cubit.load(),
      expect: () => <BluetoothRetiredState>[],
      verify: (_) => verifyNever(facts.retiredBluetoothPairings),
    );

    blocTest<BluetoothRetiredCubit, BluetoothRetiredState>(
      'load stays quiet with no pairing left',
      setUp: () =>
          when(facts.retiredBluetoothPairings).thenAnswer((_) async => 0),
      build: build,
      act: (cubit) => cubit.load(),
      expect: () => <BluetoothRetiredState>[],
    );

    test('a load still reading when the cubit closes says nothing', () async {
      final pairings = Completer<int>();
      when(facts.retiredBluetoothPairings).thenAnswer((_) => pairings.future);
      final cubit = build()..load();
      await pumpEventQueue();
      await cubit.close();
      pairings.complete(2);
      await pumpEventQueue();
      expect(cubit.state, const BluetoothRetiredState());
    });

    blocTest<BluetoothRetiredCubit, BluetoothRetiredState>(
      'markShown records the notice',
      build: build,
      act: (cubit) => cubit.markShown(),
      expect: () => <BluetoothRetiredState>[],
      verify: (_) => verify(settings.saveBluetoothRetiredNoticeShown).called(1),
    );
  });
}
