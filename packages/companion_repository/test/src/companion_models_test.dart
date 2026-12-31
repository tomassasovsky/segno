import 'dart:convert';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_repository/system.dart';
import 'package:test/test.dart';

final _tablet = CompanionDevice(
  id: 'device-1',
  installId: 'install-1',
  name: "Ana's tablet",
  pairedAt: DateTime.utc(2026, 12, 25),
  tokenHash: 'c0ffee',
);

const _certificate = ConsoleCertificate(
  pem: 'a certificate',
  privateKeyPem: 'a secret',
);

void main() {
  group(CompanionSettings, () {
    test('come back as they were saved', () {
      for (final settings in [
        const CompanionSettings(),
        CompanionSettings(
          enabled: true,
          certificate: _certificate,
          devices: [_tablet],
        ),
      ]) {
        final saved = jsonEncode(settings.toJson());
        expect(
          CompanionSettings.fromJson(jsonDecode(saved) as Map<String, Object?>),
          settings,
        );
      }
    });

    test('refuse what they did not write', () {
      for (final json in const <Map<String, Object?>>[
        {},
        {'enabled': 1, 'certificate': null, 'devices': <Object?>[]},
        {'enabled': true, 'consoleId': '9f8e', 'devices': <Object?>[]},
        {
          'enabled': true,
          'certificate': {'pem': 'a certificate'},
          'devices': <Object?>[],
        },
      ]) {
        expect(
          () => CompanionSettings.fromJson(json),
          throwsA(isA<CompanionFormatException>()),
          reason: '$json',
        );
      }
    });

    test('leave out only the devices that cannot be read', () {
      final device = _tablet.toJson();
      expect(
        CompanionSettings.fromJson({
          'enabled': true,
          'certificate': const {
            'pem': 'a certificate',
            'privateKeyPem': 'a secret',
          },
          'devices': [
            1,
            {...device}..remove('tokenHash'),
            device,
            {...device, 'pairedAt': 'yesterday'},
          ],
        }),
        CompanionSettings(
          enabled: true,
          certificate: _certificate,
          devices: [_tablet],
        ),
      );
    });
  });

  test('$CompanionSettings keep the private key out of their text', () {
    expect(
      '${const CompanionSettings(certificate: _certificate)}',
      isNot(contains('a secret')),
    );
  });

  group(CompanionDevice, () {
    test('keeps the hash of its token out of its text', () {
      expect('$_tablet', isNot(contains('c0ffee')));
    });
  });

  group(CompanionState, () {
    test('is off and empty at first', () {
      const state = CompanionState();
      expect(state.status, CompanionStatus.off);
      expect(state.code, isNull);
      expect(state.devices, isEmpty);
    });

    test('is a new one with a new code, which its text does not show', () {
      const state = CompanionState(status: CompanionStatus.on, code: '042917');
      expect(state, isNot(const CompanionState(status: CompanionStatus.on)));
      expect('$state', isNot(contains('042917')));
    });
  });

  group('system.dart', () {
    test('holds the server that the composition root builds', () {
      expect(const HttpCompanionServerClient(), isA<CompanionServerClient>());
    });
  });
}
