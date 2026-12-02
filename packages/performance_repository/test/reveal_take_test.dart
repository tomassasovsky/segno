import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno_engine/segno_engine.dart' show MockAudioEngine;

import 'helpers/fake_storage_io.dart';

void main() {
  PerformanceRepository build({Future<void> Function(String)? reveal}) =>
      PerformanceRepository(
        bootId: () => '',
        storageIo: FakeStorageIo.new,
        guards: GuardRegistry(),
        engine: MockAudioEngine(),
        exportsRoot: () async => '/exports',
        revealFolder: reveal,
      );

  group('revealTake', () {
    test("opens the take's folder through the host's file manager", () async {
      final revealed = <String>[];
      await build(reveal: (path) async => revealed.add(path))
          .revealTake('/exports/set-1');
      expect(revealed, ['/exports/set-1']);
    });

    test('does nothing without a file manager', () async {
      await expectLater(build().revealTake('/exports/set-1'), completes);
    });
  });
}
