import 'package:bloc_test/bloc_test.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';

/// A client that throws every read.
class _FailingClient implements ConsoleFactsClient {
  @override
  Future<int> retiredBluetoothPairings() async => 0;

  @override
  Stream<bool> undervoltage() => const Stream.empty();

  @override
  bool get isSupported => true;

  @override
  Future<StorageReading> storage() async => throw StateError('no disk');

  @override
  Future<ConsoleFactsReading> facts() async => throw StateError('no disk');
}

void main() {
  late SettingsRepository settings;

  ConsoleFactsCubit build({
    ConsoleFactsClient? client,
    void Function()? onNamed,
  }) => ConsoleFactsCubit(
    facts: ConsoleFactsRepository(
      client: client ?? FakeConsoleFactsClient(latency: Duration.zero),
    ),
    settings: settings,
    onNamed: onNamed,
  );

  setUp(() => settings = SettingsRepository(store: FakeKeyValueStore()));

  group('ConsoleFactsCubit', () {
    test('an unsupported build says so before anything is read', () {
      final cubit = ConsoleFactsCubit(
        facts: const ConsoleFactsRepository(
          client: UnsupportedConsoleFactsClient(),
        ),
        settings: settings,
      );
      addTearDown(cubit.close);
      expect(cubit.state.supported, isFalse);
      expect(cubit.state.hasStorage, isFalse);
    });

    blocTest<ConsoleFactsCubit, ConsoleFactsState>(
      'load reads the disk and the box',
      build: build,
      act: (cubit) => cubit.load(),
      verify: (cubit) {
        expect(cubit.state.status, ConsoleFactsStatus.ready);
        expect(cubit.state.hasStorage, isTrue);
        expect(cubit.state.facts.serial, 'VMP-16-0042');
      },
    );

    blocTest<ConsoleFactsCubit, ConsoleFactsState>(
      'a read that throws reports failure rather than zeroes drawn as facts',
      build: () => build(client: _FailingClient()),
      act: (cubit) => cubit.load(),
      verify: (cubit) {
        expect(cubit.state.status, ConsoleFactsStatus.failed);
        expect(cubit.state.hasStorage, isFalse);
      },
    );

    test('a read that throws IS the case where nothing can be drawn', () async {
      final cubit = build(client: _FailingClient());
      addTearDown(cubit.close);

      await cubit.load();

      expect(cubit.state.status, ConsoleFactsStatus.failed);
      expect(cubit.state.settled, isTrue);
      expect(cubit.state.hasStorage, isFalse);
    });

    test('a read in flight is not settled — it has not answered yet', () async {
      final cubit = build();
      addTearDown(cubit.close);
      expect(cubit.state.settled, isFalse);

      await cubit.load();
      expect(cubit.state.settled, isTrue);
    });

    test('the given name keys off the serial, and an empty one hands the box '
        'back its shipped name', () async {
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.load();

      await cubit.rename('  Stage left  ');
      expect(cubit.state.consoleName, 'Stage left');
      expect(await settings.loadConsoleName('VMP-16-0042'), 'Stage left');

      await cubit.rename('');
      expect(cubit.state.consoleName, 'VAMP 16');
      expect(await settings.loadConsoleName('VMP-16-0042'), isNull);
    });

    test('says that it has another name once the settings hold it', () async {
      final names = <String?>[];
      final cubit = build(
        onNamed: () async =>
            names.add(await settings.loadConsoleName('VMP-16-0042')),
      );
      addTearDown(cubit.close);
      await cubit.load();
      expect(names, isEmpty);

      await cubit.rename('Stage left');
      await pumpEventQueue();
      expect(names, ['Stage left']);
    });

    test('a build with no serial has nothing to hang a name off', () async {
      final cubit = build(client: const UnsupportedConsoleFactsClient());
      addTearDown(cubit.close);
      await cubit.load();

      await cubit.rename('Stage left');

      expect(cubit.state.consoleName, isEmpty);
    });

    test('a persisted name is restored on the next load', () async {
      await settings.saveConsoleName('VMP-16-0042', 'Stage left');
      final cubit = build();
      addTearDown(cubit.close);

      await cubit.load();

      expect(cubit.state.consoleName, 'Stage left');
    });
  });
}
