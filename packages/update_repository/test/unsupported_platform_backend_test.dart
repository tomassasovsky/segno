import 'package:flutter_test/flutter_test.dart';
import 'package:update_repository/update_repository.dart';

void main() {
  group('UnsupportedPlatformBackend', () {
    const backend = UnsupportedPlatformBackend();

    test('reports itself unsupported with inert reads', () async {
      expect(backend.isSupported, isFalse);
      expect(backend.channel, '');
      await backend.setChannel('experimental');
      expect(backend.channel, '');
      expect(await backend.currentVersion(), Version.none);
      expect(await backend.stagedVersion(), Version.none);
      expect(await backend.fetchManifest(), isNull);
      expect(await backend.recover(), const UpdateRecovery());
      expect(await backend.interruptedInstall(), isNull);
      await backend.clearInterrupted();
      expect(await backend.installInProgress(), isFalse);
    });

    test(
      'downloadAndStage surfaces an error rather than pretending to work',
      () {
        expect(
          backend.downloadAndStage(
            UpdateManifest(version: Version(0, 1, 0), bundle: 'b.raucb'),
          ),
          emitsError(isA<UnsupportedError>()),
        );
      },
    );

    test('a USB package is refused the same way, with no staging', () {
      expect(backend.stagingDirectory, isEmpty);
      expect(
        backend.installPackage('/staging/segno.raucb'),
        emitsError(isA<UnsupportedError>()),
      );
      // Nothing was copied, so there is nothing to discard.
      backend.discardPackage('/staging/segno.raucb');
    });

    test('cannot power off or restart without the calls to do it', () {
      expect(backend.powerOff(), throwsA(isA<UnsupportedError>()));
      expect(backend.reboot(), throwsA(isA<UnsupportedError>()));
    });

    test('powers off and restarts with the calls it was given', () async {
      final calls = <String>[];
      final powered = UnsupportedPlatformBackend(
        powerOff: () async => calls.add('powerOff'),
        reboot: () async => calls.add('reboot'),
      );

      await powered.powerOff();
      await powered.reboot();

      expect(calls, ['powerOff', 'reboot']);
    });
  });
}
