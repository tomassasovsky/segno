import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/harness.dart';

/// The shared [FakeDrive] follows the repository's `copyFile` contract, so
/// the tests that drive exports through it see what the repository does.
void main() {
  late Directory temp;
  late FakeDrive drive;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fake_drive');
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb', storageIo: FakeStorageIo());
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

  test('the fakes report no titled export (SEG-230)', () async {
    expect(await drive.exports.isEmpty, isTrue);
    expect(await NoDrive().exports.isEmpty, isTrue);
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

  test('keep both names a copy as the repository does: a dot in the '
      'directory or a leading dot is no extension', () async {
    await drive.close();
    Directory('${temp.path}/usb.v2').createSync();
    drive = FakeDrive('${temp.path}/usb.v2', storageIo: FakeStorageIo());

    await copy('notes', ConflictPolicy.keepBoth);
    expect(
      await copy('notes', ConflictPolicy.keepBoth),
      '${drive.mount}/notes (2)',
    );
    await copy('.hidden', ConflictPolicy.keepBoth);
    expect(
      await copy('.hidden', ConflictPolicy.keepBoth),
      '${drive.mount}/.hidden (2)',
    );
  });

  test('a path outside the drive is refused', () async {
    await expectLater(
      copy('../escape.wav', ConflictPolicy.replace),
      throwsArgumentError,
    );
    await expectLater(copy('', ConflictPolicy.replace), throwsArgumentError);
    expect(drive.files, isEmpty);
  });

  // Unlike the repository, the fake does not refuse a copy to a read-only
  // or a lost drive; its lease refuses another generation, and
  // leaseRefusal stands in for the guard table.
  test(
    'copies to a read-only drive, which the repository would refuse',
    () async {
      drive.status = RemovableVolumeStatus.readOnly;
      expect(await copy('a.wav', ConflictPolicy.ask), '${drive.mount}/a.wav');
    },
  );

  test('replace overwrites', () async {
    await copy('a.wav', ConflictPolicy.replace);
    expect(await copy('a.wav', ConflictPolicy.replace), '${drive.mount}/a.wav');
    expect(drive.files, ['a.wav']);
  });

  test('lists a read that gives way until it is released (SEG-58)', () {
    final read = drive.beginYieldingRead(
      drive.generation,
      ReadPurpose.audioCopy,
    );
    expect(drive.reads, [read]);
    read!.release();
    expect(drive.reads, isEmpty);
  });

  test('an acquired lease is held until it is released, or refused', () {
    final target = StorageDestination.removable(drive.generation);
    final lease = drive.acquire(target, WritePurpose.restore);
    expect(
      lease.lease,
      WriteLease(target: target, purpose: WritePurpose.restore),
    );
    expect(drive.held, [WritePurpose.restore]);
    lease.release();
    expect(drive.held, isEmpty);

    drive.leaseRefusal = const StorageFailure.io('refused');
    expect(
      () => drive.acquire(target, WritePurpose.restore),
      throwsA(drive.leaseRefusal),
    );
    expect(drive.held, isEmpty);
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
