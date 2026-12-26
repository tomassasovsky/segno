import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/cubit/low_power_cubit.dart';

class _MockFacts extends Mock implements ConsoleFactsRepository;

void main() {
  late _MockFacts facts;
  late StreamController<bool> lowPower;

  setUp(() {
    facts = _MockFacts();
    lowPower = StreamController<bool>();
    when(facts.lowPower).thenAnswer((_) => lowPower.stream);
  });

  group('LowPowerCubit', () {
    test('starts with a supply that is fine', () async {
      final cubit = LowPowerCubit(facts: facts);
      expect(cubit.state, isFalse);
      await cubit.close();
      expect(lowPower.hasListener, isFalse);
    });

    blocTest<LowPowerCubit, bool>(
      'follows the supply',
      build: () => LowPowerCubit(facts: facts),
      act: (_) => lowPower
        ..add(true)
        ..add(false),
      expect: () => [true, false],
    );
  });
}
