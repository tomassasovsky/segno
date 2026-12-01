import 'dart:io';

import 'package:appliance_client/appliance_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:update_repository/src/appliance_platform_backend.dart';
import 'package:update_repository/system.dart';
import 'package:update_repository/update_repository.dart';

/// An appliance env that answers only which files exist.
class _MarkerEnv implements ApplianceEnv {
  new(this.present);

  final Set<String> present;

  @override
  bool existsSync(String path) => present.contains(path);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  group('createPlatformUpdateBackend', () {
    test('is inert off the appliance', () {
      // A dev host has no marker files and no helper, so it gets the
      // unsupported backend and the update UI stays hidden. The helper is
      // never run there.
      final env = SystemApplianceEnv(
        run: (executable, arguments) =>
            throw StateError('$executable run off the appliance'),
        start: (executable, arguments) =>
            throw StateError('$executable started off the appliance'),
      );
      expect(createPlatformUpdateBackend(env: env).isSupported, isFalse);
    });

    final markers = {'/etc/segno/build-version', kApplianceHelperPath};

    test(
      'is the appliance backend on Linux where the markers and helper exist',
      () {
        final backend = createPlatformUpdateBackend(env: _MarkerEnv(markers));
        expect(backend, isA<AppliancePlatformBackend>());
        expect(backend.isSupported, isTrue);
      },
      skip: Platform.isLinux ? false : 'the appliance backend is Linux only',
    );

    test(
      'an inert backend still powers off and restarts through the env',
      () async {
        final verbs = <String>[];
        final env = SystemApplianceEnv(
          helperPath: '/no/helper',
          run: (executable, arguments) async {
            verbs.add(arguments.single);
            return ProcessResult(1, 0, '', '');
          },
          start: (executable, arguments) =>
              throw StateError('$executable started'),
        );
        final backend = createPlatformUpdateBackend(env: env);

        await backend.powerOff();
        await backend.reboot();

        expect(backend.isSupported, isFalse);
        expect(verbs, ['poweroff', 'reboot']);
      },
    );

    // Every host falls through to the inert backend when the appliance
    // backend is not supported.
    test('is inert where the helper is missing', () {
      final backend = createPlatformUpdateBackend(
        env: _MarkerEnv({'/etc/segno/build-version'}),
      );
      expect(backend, isA<UnsupportedPlatformBackend>());
    });
  });
}
