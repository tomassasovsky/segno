import 'package:companion_repository/companion_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:segno/companion/application/companion_device_store.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/fake_companion_server.dart';

void main() {
  group(SettingsCompanionDeviceStore, () {
    late FakeKeyValueStore store;

    SettingsCompanionDeviceStore subject() =>
        SettingsCompanionDeviceStore(SettingsRepository(store: store));

    setUp(() => store = FakeKeyValueStore());

    test('is off and knows no device on a fresh console', () async {
      expect(await subject().load(), const CompanionSettings());
    });

    test('finds the devices again after a restart', () async {
      final settings = CompanionSettings(
        enabled: true,
        certificate: const ConsoleCertificate(
          pem: 'certificate',
          privateKeyPem: 'key',
        ),
        devices: [pairedDevice('a', name: 'Tablet')],
      );
      await subject().save(settings);

      expect(await subject().load(), settings);
    });
  });
}
