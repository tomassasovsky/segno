import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/src/drive_texts.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import 'helpers/harness.dart';

void main() {
  late Directory temp;
  late FakeDrive drive;

  const folder = 'Segno/Sounds';

  setUp(() {
    temp = Directory.systemTemp.createTempSync('segno_drive_texts');
    drive = FakeDrive(temp.path, storageIo: FakeStorageIo());
  });

  tearDown(() async {
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  void onDrive(String name, String text) => File('${drive.mount}/$name')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  group('drive texts', () {
    test('reads the files of one extension in the folder, by name, a '
        'dot-named one too, but not staging or macOS ._ files', () async {
      onDrive('$folder/Warm.json', '{"a":1}');
      onDrive('$folder/Bright.JSON', '{"b":2}');
      onDrive('$folder/notes.txt', 'no');
      onDrive('$folder/.Lofi.json', '{"c":3}');
      onDrive('$folder/._Warm.json', 'mac');
      onDrive('$folder/.segno-export-Sounds/Bright.json', '{}');
      onDrive('$folder/.segno-export-x.json', '{}');
      expect(
        await drive.readDriveTexts(
          drive.generation,
          folder,
          extension: '.json',
        ),
        {'Warm': '{"a":1}', 'Bright': '{"b":2}', '.Lofi': '{"c":3}'},
      );
    });

    test('a missing folder or another drive reads nothing', () async {
      expect(
        await drive.readDriveTexts(
          drive.generation,
          folder,
          extension: '.json',
        ),
        isEmpty,
      );
      onDrive('$folder/Warm.json', '{}');
      expect(
        await drive.readDriveTexts(
          drive.generation + 1,
          folder,
          extension: '.json',
        ),
        isEmpty,
      );
    });

    test('writes each text under its name, replacing one already there, and '
        'leaves the rest', () async {
      onDrive('$folder/Warm.json', 'old');
      onDrive('$folder/Kept.json', 'kept');
      await drive.writeDriveTexts(drive.generation, folder, {
        'Warm': 'new',
        'Bright': 'b',
      }, extension: '.json');
      expect(
        await drive.readDriveTexts(
          drive.generation,
          folder,
          extension: '.json',
        ),
        {'Warm': 'new', 'Bright': 'b', 'Kept': 'kept'},
      );
      expect(drive.files.where((f) => f.contains('.segno-export-')), isEmpty);
      // The export stages beside the files, where recovery after a pulled
      // drive looks, and leaves nothing there when it ends.
      expect(
        Directory('${drive.mount}/$folder')
            .listSync()
            .map((e) => e.uri.pathSegments.where((p) => p.isNotEmpty).last)
            .toSet(),
        {'Warm.json', 'Bright.json', 'Kept.json'},
      );
    });

    test('a file that is not text is left out', () async {
      onDrive('$folder/Warm.json', '{}');
      File('${drive.mount}/$folder/Bad.json').writeAsBytesSync([0xff, 0xfe]);
      expect(
        await drive.readDriveTexts(
          drive.generation,
          folder,
          extension: '.json',
        ),
        {'Warm': '{}'},
      );
    });

    test('texts that cannot be staged fail as storage, writing nothing', () {
      final texts = DriveTexts(
        drive,
        stagingRoot: Directory('${temp.path}/missing'),
      );
      expect(
        texts.write(drive.generation, folder, {
          'Warm': '{}',
        }, extension: '.json'),
        throwsA(isA<StorageIo>()),
      );
    });
  });

  test('the repository reads and writes them on its drive', () async {
    final h = Harness();
    addTearDown(h.dispose);
    final repo = h.build(initial: [h.record(1)]);
    addTearDown(repo.dispose);
    await pumpEventQueue();
    await repo.writeDriveTexts(1, folder, {'Warm': 'w'}, extension: '.json');
    expect(await repo.readDriveTexts(1, folder, extension: '.json'), {
      'Warm': 'w',
    });
  });
}
