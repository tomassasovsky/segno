import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/library/application/keep_drive_audio.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/backing_fixture.dart';
import '../../helpers/fake_storage_io.dart';

void main() {
  group('keepDriveAudio', () {
    late BackingFixture backing;
    late FakeDrive drive;

    setUp(() {
      backing = BackingFixture();
      drive = FakeDrive('${backing.temp.path}/usb', storageIo: FakeStorageIo());
    });

    tearDown(() async {
      await drive.close();
      await backing.dispose();
    });

    test('keeps nothing when it is cancelled while the copied file is '
        'checked', () async {
      final path = '${drive.mount}/Clave.wav';
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('frames=300;clave');
      var asked = 0;

      final kept = await keepDriveAudio(
        LibraryDriveAudio(
          path: path,
          generation: drive.generation,
          drive: drive.label,
        ),
        storage: drive,
        files: backing.store,
        // The copy asks first, and goes on.
        cancelled: () => ++asked > 1,
      );

      expect(kept, isNull);
      expect(await backing.store.list(), isEmpty);
    });
  });
}
