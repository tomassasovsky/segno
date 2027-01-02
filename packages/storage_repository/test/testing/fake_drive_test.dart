import 'dart:async';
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

  test('lists the audio of its own generation as the repository does: by '
      'name, without hidden files', () async {
    for (final name in ['b.WAV', 'takes/A.mp3', 'z/b.wav', '.c.wav', 'd.txt']) {
      File('${drive.mount}/$name')
        ..createSync(recursive: true)
        ..writeAsStringSync('audio');
    }

    Future<List<String>> list(int generation) =>
        drive.listAudioFiles(generation, extensions: {'.wav', '.mp3'});

    expect(
      await list(drive.generation),
      equals([
        '${drive.mount}/takes/A.mp3',
        '${drive.mount}/b.WAV',
        '${drive.mount}/z/b.wav',
      ]),
    );
    expect(await list(drive.generation + 1), isEmpty);
  });

  group('copyAudioFile', () {
    late File source;

    setUp(() {
      source = File('${drive.mount}/a.wav')..writeAsStringSync('audio');
    });

    Future<String> copyIn({
      void Function(double fraction)? onProgress,
      bool Function()? cancelled,
    }) => drive.copyAudioFile(
      generation: drive.generation,
      sourcePath: source.path,
      stagingDirectory: '${temp.path}/staging',
      onProgress: onProgress,
      cancelled: cancelled,
    );

    test('copies the file, once it is no longer held', () async {
      final progress = <double>[];
      drive
        ..hold = Completer<void>()
        ..heldAt = 2;

      final copied = copyIn(onProgress: progress.add);
      expect(progress, equals([0.4]));
      drive.hold!.complete();

      expect(File(await copied).readAsStringSync(), equals('audio'));
      expect(drive.leasePurposes, equals([WritePurpose.audioImport]));
    });

    test('fails as the repository does, and copies nothing', () async {
      await expectLater(
        copyIn(cancelled: () => true),
        throwsA(isA<DriveExportCancelled>()),
      );
      drive.present = false;
      await expectLater(
        copyIn(),
        throwsA(StorageFailure.volumeLost(drive.generation)),
      );
      drive.leaseRefusal = const StorageFailure.io('refused');
      await expectLater(copyIn(), throwsA(drive.leaseRefusal));

      expect(Directory('${temp.path}/staging').existsSync(), isFalse);
    });
  });

  group(FakeDrives, () {
    late FakeDrive other;
    late FakeDrives both;

    setUp(() {
      Directory('${temp.path}/usb2').createSync();
      other = FakeDrive(
        '${temp.path}/usb2',
        storageIo: FakeStorageIo(),
        generation: 4,
        label: 'STUDIO',
      );
      both = FakeDrives([drive, other]);
    });
    tearDown(() => both.close());

    test('lists the drives that are in, and announces changes', () async {
      final announced = both.volumes.first;
      both.announce();
      expect(await announced, [drive.volume, other.volume]);
      drive.present = false;
      expect(both.current, [other.volume]);
    });

    test('lists the audio of the drive it is asked about', () async {
      File('${drive.mount}/a.wav').writeAsStringSync('audio');
      File('${other.mount}/b.wav').writeAsStringSync('audio');

      expect(
        await both.listAudioFiles(other.generation, extensions: {'.wav'}),
        equals(['${other.mount}/b.wav']),
      );
    });

    test('answers for the space of the drive it is asked about', () async {
      drive.spaceAnswer = const (totalBytes: 10, freeBytes: 1);
      other.spaceAnswer = const (totalBytes: 10, freeBytes: 2);

      expect(
        await both.space(const StorageDestination.removable(4)),
        other.spaceAnswer,
      );
      expect(await both.space(const StorageDestination.internal()), isNull);
    });

    test('exports to the drive it names', () async {
      await both.exportToDrive(
        DriveExportPlan(
          name: 'take',
          folder: 'Performances',
          files: [DriveExportFile(source('take.wav'), '{name}.wav')],
        ),
        generation: 4,
        policy: ConflictPolicy.ask,
        purpose: WritePurpose.export,
      );

      expect(other.files, ['Performances/take.wav']);
      expect(drive.files, isEmpty);
    });

    test('holds the drive it names', () {
      final lease = both.acquire(
        const StorageDestination.removable(4),
        WritePurpose.restore,
      );
      expect(other.held, [WritePurpose.restore]);
      expect(drive.held, isEmpty);

      lease.release();
      expect(other.held, isEmpty);
    });

    test('reads the text files of the drive it names', () async {
      await other.writeDriveTexts(4, 'Sounds', {
        'Lead': 'one',
      }, extension: '.txt');

      expect(await both.readDriveTexts(4, 'Sounds', extension: '.txt'), {
        'Lead': 'one',
      });
      expect(
        await both.readDriveTexts(3, 'Sounds', extension: '.txt'),
        isEmpty,
      );
    });

    test('reports no titled export, and what it does not fake '
        'throws', () async {
      expect(await both.exports.isEmpty, isTrue);
      expect(() => both.leases, throwsUnimplementedError);
    });
  });
}
