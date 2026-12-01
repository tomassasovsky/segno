import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

/// The shared [FakeDrive] follows the repository's `copyFile` contract, so
/// the tests that drive exports through it see what the repository does.
void main() {
  late Directory temp;
  late FakeDrive drive;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fake_drive');
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb');
  });
  tearDown(() async {
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  String source(String name) =>
      (File('${temp.path}/$name')..writeAsBytesSync([1])).path;

  Future<String> copy(String relativePath, ConflictPolicy policy) =>
      drive.copyFile(
        source('take.wav'),
        StorageDestination.removable(drive.generation),
        relativePath,
        onConflict: policy,
      );

  test('reports its drive while present, and announces changes', () async {
    final announced = drive.volumes.first;
    drive.announce();
    expect(await announced, [drive.volume]);
    expect(drive.current, [drive.volume]);
    drive.present = false;
    expect(drive.current, isEmpty);
  });

  test('a taken name is refused under ask', () async {
    await copy('a.wav', ConflictPolicy.ask);
    await expectLater(
      copy('a.wav', ConflictPolicy.ask),
      throwsA(isA<NameConflict>()),
    );
  });

  test('keep both takes the next free number, with or without an '
      'extension', () async {
    await copy('a.wav', ConflictPolicy.keepBoth);
    await copy('a.wav', ConflictPolicy.keepBoth);
    expect(
      await copy('a.wav', ConflictPolicy.keepBoth),
      '${drive.mount}/a (3).wav',
    );
    await copy('notes', ConflictPolicy.keepBoth);
    expect(
      await copy('notes', ConflictPolicy.keepBoth),
      '${drive.mount}/notes (2)',
    );
  });

  test('replace overwrites', () async {
    await copy('a.wav', ConflictPolicy.replace);
    expect(await copy('a.wav', ConflictPolicy.replace), '${drive.mount}/a.wav');
    expect(drive.files, ['a.wav']);
  });

  test('what it does not fake throws', () {
    expect(() => drive.dispose(), throwsUnimplementedError);
  });

  test('NoDrive has no volume and fakes nothing else', () async {
    final none = NoDrive();
    expect(none.current, isEmpty);
    expect(await none.volumes.isEmpty, isTrue);
    expect(none.dispose, throwsUnimplementedError);
  });
}
