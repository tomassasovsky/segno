import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:segno/companion/application/companion_console_name.dart';
import 'package:settings_repository/settings_repository.dart';

class _BrokenFacts extends UnsupportedConsoleFactsClient {
  @override
  Future<ConsoleFactsReading> facts() async => throw StateError('no disk');
}

void main() {
  group('companionConsoleName', () {
    late SettingsRepository settings;

    setUp(() => settings = SettingsRepository(store: FakeKeyValueStore()));

    Future<String> nameOf(ConsoleFactsClient client) => companionConsoleName(
      facts: ConsoleFactsRepository(client: client),
      settings: settings,
    );

    test('is the name the player gave the console', () async {
      final client = FakeConsoleFactsClient(latency: Duration.zero);
      final serial = (await client.facts()).serial;
      await settings.saveConsoleName(serial, 'Stage left');

      expect(await nameOf(client), 'Stage left');
    });

    test('is Segno on a build that has no serial', () async {
      expect(await nameOf(const UnsupportedConsoleFactsClient()), 'Segno');
    });

    test('is Segno when the facts cannot be read', () async {
      expect(await nameOf(_BrokenFacts()), 'Segno');
    });
  });
}
