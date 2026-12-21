import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
        'dot-named one too, but not staging or macOS ._ files', () {
      onDrive('$folder/Warm.json', '{"a":1}');
      onDrive('$folder/Bright.JSON', '{"b":2}');
      onDrive('$folder/notes.txt', 'no');
      onDrive('$folder/.Lofi.json', '{"c":3}');
      onDrive('$folder/._Warm.json', 'mac');
      onDrive('$folder/.segno-export-Sounds/Bright.json', '{}');
      onDrive('$folder/.segno-export-x.json', '{}');
      expect(
        drive.readDriveTexts(drive.generation, folder, extension: '.json'),
        {'Warm': '{"a":1}', 'Bright': '{"b":2}', '.Lofi': '{"c":3}'},
      );
    });

    test('a missing folder or another drive reads nothing', () {
      expect(
        drive.readDriveTexts(drive.generation, folder, extension: '.json'),
        isEmpty,
      );
      onDrive('$folder/Warm.json', '{}');
      expect(
        drive.readDriveTexts(drive.generation + 1, folder, extension: '.json'),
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
        drive.readDriveTexts(drive.generation, folder, extension: '.json'),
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
  });
}
