import 'package:flutter_test/flutter_test.dart';
import 'package:update_repository/update_repository.dart';

/// A configurable in-memory backend for exercising [UpdateRepository]'s policy.
class _FakeBackend implements PlatformUpdateBackend {
  new({
    this.isSupported = true,
    this.channel = 'experimental',
    Version? current,
    Version? staged,
    this.manifest,
  }) : current = current ?? Version(0, 1, 0),
       staged = staged ?? Version.none;

  @override
  bool isSupported;
  @override
  String channel;
  Version current;
  Version staged;
  UpdateManifest? manifest;

  int fetchCount = 0;
  UpdateManifest? stagedArg;

  @override
  Future<void> setChannel(String channel) async {
    this.channel = normalizeUpdateChannel(channel);
  }

  @override
  Future<Version> currentVersion() async => current;

  @override
  Future<Version> stagedVersion() async => staged;

  UpdateRecovery recovery = const UpdateRecovery();
  int recoverCount = 0;
  int clearInterruptedCount = 0;

  @override
  Future<UpdateRecovery> recover() async {
    recoverCount++;
    return recovery;
  }

  @override
  Future<void> clearInterrupted() async => clearInterruptedCount++;

  bool installing = false;
  int installInProgressCount = 0;

  Version? interrupted;
  int interruptedInstallCount = 0;

  @override
  Future<Version?> interruptedInstall() async {
    interruptedInstallCount++;
    return interrupted;
  }

  @override
  Future<bool> installInProgress() async {
    installInProgressCount++;
    return installing;
  }

  @override
  Future<UpdateManifest?> fetchManifest() async {
    fetchCount++;
    return manifest;
  }

  @override
  Stream<double> downloadAndStage(UpdateManifest manifest) async* {
    stagedArg = manifest;
    yield 0.5;
    yield 1;
  }

  String? packageArg;

  @override
  String get stagingDirectory => '/staging';

  @override
  Stream<double> installPackage(String path) async* {
    packageArg = path;
    yield 0.25;
    yield 1;
  }

  String? discardedArg;

  @override
  void discardPackage(String path) => discardedArg = path;

  final powerCalls = <String>[];

  @override
  Future<void> powerOff() async => powerCalls.add('powerOff');

  @override
  Future<void> reboot() async => powerCalls.add('reboot');
}

/// Builds a manifest with minor component [minor] (e.g. `_manifest(2)` ==
/// `0.2.0`), so tests read naturally as small ascending "build numbers" while
/// exercising real semver precedence underneath.
UpdateManifest _manifest(int minor) => UpdateManifest(
  version: Version(0, minor, 0),
  bundle: 'b$minor.raucb',
  sha256: 's',
);

void main() {
  group('UpdateRepository.checkForUpdate', () {
    test(
      'returns the manifest when strictly newer than current and staged',
      () async {
        final backend = _FakeBackend(manifest: _manifest(2));
        final repo = UpdateRepository(backend: backend);

        expect(await repo.checkForUpdate(), _manifest(2));
        expect(backend.fetchCount, 1);
      },
    );

    test(
      'returns null when the published build is not newer than current',
      () async {
        final repo = UpdateRepository(
          backend: _FakeBackend(
            current: Version(0, 2, 0),
            manifest: _manifest(2),
          ),
        );
        expect(await repo.checkForUpdate(), isNull);
      },
    );

    test('returns null when the published build is already staged', () async {
      final repo = UpdateRepository(
        backend: _FakeBackend(staged: Version(0, 2, 0), manifest: _manifest(2)),
      );
      expect(await repo.checkForUpdate(), isNull);
    });

    test('returns null when nothing is published', () async {
      final repo = UpdateRepository(backend: _FakeBackend());
      expect(await repo.checkForUpdate(), isNull);
    });

    test(
      'a production release outranks its own experimental prerelease',
      () async {
        final repo = UpdateRepository(
          backend: _FakeBackend(
            current: Version.parse('0.2.0-experimental.9'),
            manifest: UpdateManifest(
              version: Version(0, 2, 0),
              bundle: 'b.raucb',
            ),
          ),
        );
        expect(await repo.checkForUpdate(), isNotNull);
      },
    );

    test(
      'returns null (and never fetches) on an unsupported platform',
      () async {
        final backend = _FakeBackend(
          isSupported: false,
          manifest: _manifest(9),
        );
        final repo = UpdateRepository(backend: backend);

        expect(await repo.checkForUpdate(), isNull);
        expect(backend.fetchCount, 0);
      },
    );
  });

  group('UpdateRepository delegation', () {
    test('exposes backend identity/version members', () async {
      final backend = _FakeBackend(
        channel: 'production',
        current: Version(0, 5, 0),
        staged: Version(0, 6, 0),
      );
      final repo = UpdateRepository(backend: backend);

      expect(repo.isSupported, isTrue);
      expect(repo.channel, 'production');
      await repo.setChannel('experimental');
      expect(repo.channel, 'experimental');
      expect(await repo.currentVersion(), Version(0, 5, 0));
      expect(await repo.stagedVersion(), Version(0, 6, 0));
    });

    test('recover forwards what the backend read', () async {
      final backend = _FakeBackend()
        ..recovery = UpdateRecovery(
          rolledBack: Version(0, 6, 0),
          interrupted: Version(0, 7, 0),
        );
      final repo = UpdateRepository(backend: backend);

      expect(
        await repo.recover(),
        UpdateRecovery(
          rolledBack: Version(0, 6, 0),
          interrupted: Version(0, 7, 0),
        ),
      );
    });

    test('recover never asks an unsupported backend', () async {
      final backend = _FakeBackend(isSupported: false)
        ..recovery = UpdateRecovery(interrupted: Version(0, 7, 0));
      final repo = UpdateRepository(backend: backend);

      expect(await repo.recover(), const UpdateRecovery());
      expect(backend.recoverCount, 0);
    });

    test("installInProgress reports the backend's installer", () async {
      final backend = _FakeBackend()..installing = true;
      final repo = UpdateRepository(backend: backend);

      expect(await repo.installInProgress(), isTrue);
      backend.installing = false;
      expect(await repo.installInProgress(), isFalse);
    });

    test('installInProgress never asks an unsupported backend', () async {
      final backend = _FakeBackend(isSupported: false)..installing = true;
      final repo = UpdateRepository(backend: backend);

      expect(await repo.installInProgress(), isFalse);
      expect(backend.installInProgressCount, 0);
    });

    test("interruptedInstall reports the backend's cut-off install", () async {
      final backend = _FakeBackend()..interrupted = Version.parse('0.7.0');
      final repo = UpdateRepository(backend: backend);

      expect(await repo.interruptedInstall(), Version.parse('0.7.0'));
      backend.interrupted = null;
      expect(await repo.interruptedInstall(), isNull);
    });

    test('interruptedInstall never asks an unsupported backend', () async {
      final backend = _FakeBackend(isSupported: false)
        ..interrupted = Version.parse('0.7.0');
      final repo = UpdateRepository(backend: backend);

      expect(await repo.interruptedInstall(), isNull);
      expect(backend.interruptedInstallCount, 0);
    });

    test('clearInterrupted forwards to the backend', () async {
      final backend = _FakeBackend();
      await UpdateRepository(backend: backend).clearInterrupted();
      expect(backend.clearInterruptedCount, 1);
    });

    test('installPackage forwards the path and streams progress', () async {
      final backend = _FakeBackend();
      final repo = UpdateRepository(backend: backend);

      expect(repo.stagingDirectory, '/staging');
      final progress = await repo
          .installPackage('/staging/segno.raucb')
          .toList();

      expect(progress, [0.25, 1.0]);
      expect(backend.packageArg, '/staging/segno.raucb');
    });

    test('powerOff and reboot go to the backend', () async {
      final backend = _FakeBackend();
      final repo = UpdateRepository(backend: backend);

      await repo.powerOff();
      await repo.reboot();

      expect(backend.powerCalls, ['powerOff', 'reboot']);
    });

    test('discardPackage forwards the path', () {
      final backend = _FakeBackend();
      UpdateRepository(backend: backend).discardPackage('/staging/x.raucb');
      expect(backend.discardedArg, '/staging/x.raucb');
    });

    test(
      'downloadAndStage forwards the manifest and streams progress',
      () async {
        final backend = _FakeBackend();
        final repo = UpdateRepository(backend: backend);

        final progress = await repo.downloadAndStage(_manifest(2)).toList();

        expect(progress, [0.5, 1.0]);
        expect(backend.stagedArg, _manifest(2));
      },
    );
  });
}
