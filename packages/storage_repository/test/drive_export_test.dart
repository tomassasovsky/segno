import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:storage_repository/src/drive_export.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import 'helpers/harness.dart';

void main() {
  /// What the next export calls at each step of its swap.
  void Function(String step)? onSwapStep;
  late Directory temp;
  late String internal;
  late FakeDrive drive;

  const perf = 'Segno/Performances';

  setUp(() {
    temp = Directory.systemTemp.createTempSync('segno_audio_export');
    internal = '${temp.path}/internal';
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb', storageIo: FakeStorageIo());
  });

  tearDown(() async {
    onSwapStep = null;
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  /// An internal file of [bytes] bytes, each [fill].
  String source(String relative, {int bytes = 4, int fill = 1}) {
    final file = File('$internal/$relative')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List.filled(bytes, fill));
    return file.path;
  }

  /// Puts [relative] on the drive, holding [fill].
  void onDrive(String relative, {int fill = 9}) =>
      File('${drive.mount}/$relative')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([fill]);

  /// Every file on the drive and its bytes.
  Map<String, List<int>> driveBytes() => {
    for (final f in drive.files) f: File('${drive.mount}/$f').readAsBytesSync(),
  };

  final earlier = RegExp(r'^Evening loop( · Part \d{3})?\.wav$');

  DriveExportPlan parts(int count, {int fill = 1}) => DriveExportPlan(
    name: 'Evening loop',
    folder: perf,
    earlier: earlier,
    files: [
      for (var i = 1; i <= count; i++)
        DriveExportFile(
          source('take/master-00$i.wav', fill: fill),
          '{name} · Part 00$i.wav',
        ),
    ],
  );

  DriveExportPlan package({int fill = 1}) => DriveExportPlan(
    name: 'Evening loop',
    folder: perf,
    package: true,
    files: [
      DriveExportFile(
        source('take/master-001.wav', fill: fill),
        'master-001.wav',
      ),
      DriveExportFile(
        source('take/stems/wet/track0.wav', fill: fill),
        'stems/wet/track0.wav',
      ),
      DriveExportFile(source('take/project.als', fill: fill), 'project.als'),
    ],
  );

  Future<String> run(
    DriveExportPlan plan, {
    ConflictPolicy policy = ConflictPolicy.ask,
    bool Function()? cancelled,
    void Function(double)? onProgress,
  }) => drive.exportToDrive(
    plan,
    generation: drive.generation,
    policy: policy,
    purpose: WritePurpose.export,
    cancelled: cancelled,
    onProgress: onProgress,
    onSwapStep: onSwapStep,
  );

  /// Every internal file and its bytes, to prove an export only read them.
  Map<String, List<int>> internalBytes() => {
    for (final e in Directory(internal).listSync(recursive: true))
      if (e is File) e.path: e.readAsBytesSync(),
  };

  const staging = '$perf/${StorageRepository.exportStagingPrefix}Evening loop';
  const aside = '$staging.old';

  group('loose files', () {
    test('copies each part once into the export staging, under the lease, '
        'then places them as consecutive files', () async {
      final progress = <double>[];

      final at = await run(parts(3), onProgress: progress.add);

      expect(at, '$perf/Evening loop · Part 001.wav');
      expect(drive.leasePurposes, [WritePurpose.export]);
      expect(drive.copies.map((c) => (c.relativePath, c.policy)), [
        for (var i = 1; i <= 3; i++)
          ('$staging/Evening loop · Part 00$i.wav', ConflictPolicy.replace),
      ]);
      expect(drive.files, [
        for (var i = 1; i <= 3; i++) '$perf/Evening loop · Part 00$i.wav',
      ]);
      expect(progress.last, 1);
      // The volume is synced once the swap and its clean-up are done.
      expect(drive.volumeSyncs, [drive.files]);
    });

    test('is reported only once the volume sync after the swap has finished '
        '(#1797)', () async {
      drive.syncHold = Completer<void>();
      var reported = false;

      final export = run(parts(2)).then((_) => reported = true);
      await pumpEventQueue();

      // Every file is in place and nothing of the swap is left...
      expect(drive.volumeSyncs, [
        [
          '$perf/Evening loop · Part 001.wav',
          '$perf/Evening loop · Part 002.wav',
        ],
      ]);
      expect(
        Directory('${drive.mount}/$perf').listSync().map((e) => e.path),
        isNot(contains(contains(StorageRepository.exportStagingPrefix))),
      );
      // ...but the export is not done until the sync is.
      expect(reported, isFalse);

      drive.syncHold!.complete();
      await export;
      expect(reported, isTrue);
    });

    test('a volume sync the drive refuses fails the export', () async {
      drive.failOnSync = const StorageFailure.io('Input/output error');

      await expectLater(run(parts(2)), throwsA(isA<StorageIo>()));
    });

    test(
      'ask reports a name already on the drive before writing anything',
      () async {
        onDrive('$perf/Evening loop · Part 002.wav');

        await expectLater(
          run(parts(3)),
          throwsA(
            isA<NameConflict>().having(
              (c) => c.existingPath,
              'existingPath',
              '${drive.mount}/$perf/Evening loop · Part 002.wav',
            ),
          ),
        );
        expect(drive.copies, isEmpty);
      },
    );

    test('Keep both gives every part the first free name', () async {
      onDrive('$perf/Evening loop · Part 002.wav');
      onDrive('$perf/Evening loop (2) · Part 001.wav');

      await run(parts(2), policy: ConflictPolicy.keepBoth);

      expect(
        drive.files,
        containsAll([
          '$perf/Evening loop (3) · Part 001.wav',
          '$perf/Evening loop (3) · Part 002.wav',
        ]),
      );
      expect(drive.files, hasLength(4));
    });

    test(
      'Replace swaps the earlier export whole, its extra parts too',
      () async {
        for (var i = 1; i <= 3; i++) {
          onDrive('$perf/Evening loop · Part 00$i.wav');
        }
        onDrive('$perf/Evening loop.wav');
        onDrive('$perf/Other.wav');

        await run(parts(2, fill: 5), policy: ConflictPolicy.replace);

        expect(driveBytes(), {
          '$perf/Evening loop · Part 001.wav': [5, 5, 5, 5],
          '$perf/Evening loop · Part 002.wav': [5, 5, 5, 5],
          '$perf/Other.wav': [9],
        });
      },
    );

    for (final failure in <Exception>[
      const StorageFailure.full(),
      const StorageFailure.volumeLost(3),
      const StorageFailure.readOnly(),
      const StorageFailure.io('write error'),
    ]) {
      test('$failure on the third part leaves the drive and the recording '
          'as they were', () async {
        onDrive('$perf/Other.wav');
        final plan = parts(3);
        final before = internalBytes();
        drive
          ..failOnCopy = 3
          ..failure = failure;

        await expectLater(run(plan), throwsA(failure));

        expect(drive.copies, hasLength(3));
        expect(drive.files, ['$perf/Other.wav']);
        expect(internalBytes(), before);
      });
    }

    test('a Replace that fails or is cancelled part-way leaves the earlier '
        'export byte for byte', () async {
      for (var i = 1; i <= 3; i++) {
        onDrive('$perf/Evening loop · Part 00$i.wav', fill: i);
      }
      final before = driveBytes();

      drive.failOnCopy = 2;
      await expectLater(
        run(parts(3, fill: 5), policy: ConflictPolicy.replace),
        throwsA(isA<StorageIo>()),
      );
      expect(driveBytes(), before);

      drive.failOnCopy = null;
      var asked = 0;
      await expectLater(
        run(
          parts(3, fill: 5),
          policy: ConflictPolicy.replace,
          cancelled: () => ++asked > 2,
        ),
        throwsA(isA<DriveExportCancelled>()),
      );
      expect(driveBytes(), before);
    });

    test(
      'a rename refused during the swap puts the earlier export back',
      () async {
        for (var i = 1; i <= 3; i++) {
          onDrive('$perf/Evening loop · Part 00$i.wav', fill: i);
        }
        final before = driveBytes();
        onSwapStep = (step) {
          if (step == 'placed Evening loop · Part 001.wav') {
            throw const FileSystemException('unplugged');
          }
        };

        await expectLater(
          run(parts(2, fill: 5), policy: ConflictPolicy.replace),
          throwsA(isA<StorageIo>()),
        );

        expect(driveBytes(), before);
      },
    );
  });

  test('a package placed before a refused rename is taken away again, and '
      'the earlier one put back', () async {
    onDrive('$perf/Evening loop/old.wav', fill: 7);
    final before = driveBytes();
    onSwapStep = (step) {
      if (step == 'placed Evening loop') {
        throw const FileSystemException('unplugged');
      }
    };

    await expectLater(
      run(package(fill: 5), policy: ConflictPolicy.replace),
      throwsA(isA<StorageIo>()),
    );

    expect(driveBytes(), before);
  });

  test('a staged file gone before it is placed fails the export and puts '
      'the earlier one back', () async {
    onDrive('$perf/Evening loop · Part 001.wav', fill: 3);
    final before = driveBytes();
    onSwapStep = (step) {
      if (step == 'aside') {
        File('${drive.mount}/$staging/Evening loop · Part 001.wav')
            .deleteSync();
      }
    };

    await expectLater(
      run(parts(1, fill: 5), policy: ConflictPolicy.replace),
      throwsA(
        isA<StorageIo>().having((e) => e.reason, 'reason', 'nothing to move'),
      ),
    );

    expect(driveBytes(), before);
  });

  test('a source that cannot be read fails the export typed', () async {
    final plan = DriveExportPlan(
      name: 'Evening loop',
      folder: perf,
      files: [DriveExportFile('$internal/missing.wav', '{name}.wav')],
    );

    await expectLater(run(plan), throwsA(isA<StorageIo>()));
    expect(drive.files, isEmpty);
  });

  test('a leftover the next export cannot read fails it typed, before it '
      'copies anything', () async {
    final list = File('${drive.mount}/$aside/${DriveExport.targetsName}')
      ..createSync(recursive: true)
      ..writeAsStringSync('Evening loop · Part 001.wav');
    Process.runSync('chmod', ['a-r', list.path]);
    addTearDown(() => Process.runSync('chmod', ['u+r', list.path]));

    await expectLater(run(parts(1)), throwsA(isA<StorageIo>()));
    expect(drive.copies, isEmpty);
  });

  test('a cancelled export says so', () {
    expect('${const DriveExportCancelled()}', 'the export was cancelled');
  });

  test('a Replace stopped while it moves the earlier parts aside keeps the '
      'ones not moved yet and puts back the moved ones', () async {
    for (var i = 1; i <= 2; i++) {
      onDrive('$perf/Evening loop · Part 00$i.wav', fill: i);
    }
    final before = driveBytes();
    onSwapStep = (step) {
      if (step == 'aside Evening loop · Part 002.wav') {
        throw const FileSystemException('unplugged');
      }
    };

    await expectLater(
      run(parts(2, fill: 5), policy: ConflictPolicy.replace),
      throwsA(isA<StorageIo>()),
    );

    expect(driveBytes(), before);
  });

  test('a cut after the commit point keeps the new export: the next export '
      'only clears what is left aside', () async {
    onDrive('$perf/Evening loop/old.wav', fill: 7);
    onSwapStep = (step) {
      if (step == 'committed') throw const _Cut();
    };

    await expectLater(
      run(package(fill: 5), policy: ConflictPolicy.replace),
      throwsA(isA<_Cut>()),
    );
    onSwapStep = null;
    DriveExport(drive, FakeStorageIo()).recoverFolder('${drive.mount}/$perf');

    expect(driveBytes(), {
      '$perf/Evening loop/master-001.wav': [5, 5, 5, 5],
      '$perf/Evening loop/project.als': [5, 5, 5, 5],
      '$perf/Evening loop/stems/wet/track0.wav': [5, 5, 5, 5],
    });
  });

  group('space', () {
    test(
      'an export larger than the free space is refused before any copy',
      () async {
        drive.spaceAnswer = const (totalBytes: 100, freeBytes: 11);

        await expectLater(run(parts(3)), throwsA(isA<StorageFull>()));
        expect(drive.copies, isEmpty);
      },
    );

    test('one that fits, or an unknown free space, goes ahead', () async {
      drive.spaceAnswer = const (totalBytes: 100, freeBytes: 12);
      await run(parts(3));
      expect(drive.copies, hasLength(3));
    });
  });

  group('a file larger than the drive holds (#1794)', () {
    /// An internal file [bytes] long, sparse: nothing is written to it.
    String sparse(String relative, int bytes) {
      final file = File('$internal/$relative')
        ..parent.createSync(recursive: true)
        ..createSync();
      file.openSync(mode: FileMode.write)
        ..truncateSync(bytes)
        ..closeSync();
      return file.path;
    }

    Future<void> driveOf(String fsType) async {
      await drive.close();
      drive = FakeDrive(
        '${temp.path}/usb',
        storageIo: FakeStorageIo(),
        fsType: fsType,
      );
    }

    DriveExportPlan withLongStem(int bytes) => DriveExportPlan(
      name: 'Evening loop',
      folder: perf,
      package: true,
      files: [
        DriveExportFile(source('take/project.als'), 'project.als'),
        DriveExportFile(
          sparse('take/stems/wet/master.wav', bytes),
          'stems/wet/master.wav',
        ),
      ],
    );

    test('a FAT32 drive refuses a file of 4 GiB before anything on it is '
        'touched', () async {
      await driveOf('vfat');
      // An earlier export's leftovers stay as they are too.
      onDrive('$staging/project.als');

      await expectLater(
        run(withLongStem(1 << 32)),
        throwsA(
          const StorageFailure.fileTooLarge(
            fsType: 'vfat',
            maxFileBytes: 0xFFFFFFFF,
            fileBytes: 1 << 32,
          ),
        ),
      );
      expect(drive.copies, isEmpty);
      expect(drive.files, ['$staging/project.als']);
    });

    test('a FAT32 drive takes a file one byte under 4 GiB', () async {
      await driveOf('vfat');
      // Stops at the long file's copy: it got past the check.
      drive
        ..failOnCopy = 2
        ..failure = const StorageFailure.io('stopped here');

      await expectLater(
        run(withLongStem(0xFFFFFFFF)),
        throwsA(isA<StorageIo>()),
      );
      expect(drive.copies, hasLength(2));
      expect(drive.copies.last.relativePath, endsWith('stems/wet/master.wav'));
    });

    test('an exFAT drive takes a file of 4 GiB', () async {
      await driveOf('exfat');
      drive
        ..failOnCopy = 2
        ..failure = const StorageFailure.io('stopped here');

      await expectLater(run(withLongStem(1 << 32)), throwsA(isA<StorageIo>()));
      expect(drive.copies, hasLength(2));
    });
  });

  group('a package', () {
    test('appears as one directory once every file is in it, its paths '
        'kept', () async {
      final at = await run(package());

      expect(at, '$perf/Evening loop');
      expect(drive.files, [
        '$perf/Evening loop/master-001.wav',
        '$perf/Evening loop/project.als',
        '$perf/Evening loop/stems/wet/track0.wav',
      ]);
      expect(drive.copies.map((c) => (c.relativePath, c.policy)), [
        ('$staging/Evening loop/master-001.wav', ConflictPolicy.replace),
        ('$staging/Evening loop/stems/wet/track0.wav', ConflictPolicy.replace),
        ('$staging/Evening loop/project.als', ConflictPolicy.replace),
      ]);
      expect(drive.volumeSyncs, [drive.files]);
    });

    test(
      "holds its empty folders, a Live Project's among them (#1837)",
      () async {
        await run(
          DriveExportPlan(
            name: 'Evening loop',
            folder: perf,
            package: true,
            files: package().files,
            folders: const ['Ableton Project Info'],
          ),
        );

        final info = Directory(
          '${drive.mount}/$perf/Evening loop/Ableton Project Info',
        );
        expect(info.existsSync(), isTrue);
        expect(info.listSync(), isEmpty);
        expect(Directory('${drive.mount}/$staging').existsSync(), isFalse);
      },
    );

    test('ask reports the directory already there before writing', () async {
      onDrive('$perf/Evening loop/old.wav');

      await expectLater(run(package()), throwsA(isA<NameConflict>()));
      expect(drive.copies, isEmpty);
    });

    test('Keep both writes beside it; Replace swaps it whole', () async {
      onDrive('$perf/Evening loop/old.wav');

      await run(package(), policy: ConflictPolicy.keepBoth);
      expect(drive.files, contains('$perf/Evening loop (2)/project.als'));
      expect(drive.files, contains('$perf/Evening loop/old.wav'));

      await run(package(), policy: ConflictPolicy.replace);
      expect(drive.files.where((f) => f.startsWith('$perf/Evening loop/')), [
        '$perf/Evening loop/master-001.wav',
        '$perf/Evening loop/project.als',
        '$perf/Evening loop/stems/wet/track0.wav',
      ]);
      expect(
        drive.files.where(
          (f) => f.contains(StorageRepository.exportStagingPrefix),
        ),
        isEmpty,
      );
    });

    for (final failure in <Exception>[
      const StorageFailure.full(),
      const StorageFailure.volumeLost(3),
      const StorageFailure.readOnly(),
      const StorageFailure.io('write error'),
    ]) {
      test(
        '$failure part-way leaves no package and no staging on the drive',
        () async {
          onDrive('$perf/Other.wav');
          final plan = package();
          final before = internalBytes();
          drive
            ..failOnCopy = 2
            ..failure = failure;

          await expectLater(run(plan), throwsA(failure));

          expect(drive.files, ['$perf/Other.wav']);
          expect(internalBytes(), before);
        },
      );
    }

    test('a cancel after the last file still leaves nothing', () async {
      // Asked before each of the three files and before its write.
      var asked = 0;

      await expectLater(
        run(package(), cancelled: () => ++asked > 6),
        throwsA(isA<DriveExportCancelled>()),
      );

      expect(drive.copies, hasLength(3));
      expect(drive.files, isEmpty);
    });

    test('a Replace refused between its renames puts the old package back '
        'at once', () async {
      onDrive('$perf/Evening loop/old.wav', fill: 7);
      final before = driveBytes();
      onSwapStep = (step) {
        if (step == 'aside') throw const FileSystemException('unplugged');
      };

      await expectLater(
        run(package(), policy: ConflictPolicy.replace),
        throwsA(isA<StorageIo>()),
      );

      expect(driveBytes(), before);
    });
  });

  group('two exports into one folder at once', () {
    test("the second one's recovery leaves the first one's staging alone, so "
        'both land whole', () async {
      final hold = Completer<void>();
      // The first export stops on its second file, its first one staged.
      drive.beforeCopy = (copy) {
        if (copy == 2) drive.hold = hold;
      };
      final first = run(package());
      while (drive.copies.length < 2) {
        await pumpEventQueue();
      }
      final second = run(
        DriveExportPlan(
          name: 'Acoustic set',
          folder: perf,
          files: [
            DriveExportFile(
              source('other/master-001.wav', fill: 2),
              '{name}.wav',
            ),
          ],
        ),
      );
      await pumpEventQueue();

      expect(
        File('${drive.mount}/$staging/Evening loop/master-001.wav')
            .existsSync(),
        isTrue,
      );
      hold.complete();
      await Future.wait([first, second]);
      expect(drive.files, [
        '$perf/Acoustic set.wav',
        '$perf/Evening loop/master-001.wav',
        '$perf/Evening loop/project.als',
        '$perf/Evening loop/stems/wet/track0.wav',
      ]);
    });
  });

  group('two exports of one name at once', () {
    test('Keep both gives the second the next free name, as it would one '
        'after the other', () async {
      final hold = Completer<void>();
      drive.beforeCopy = (copy) {
        if (copy == 2) drive.hold = hold;
      };
      final first = run(package(), policy: ConflictPolicy.keepBoth);
      while (drive.copies.length < 2) {
        await pumpEventQueue();
      }
      final second = run(package(), policy: ConflictPolicy.keepBoth);
      await pumpEventQueue();
      // The second waits for the first's turn in the folder.
      expect(drive.copies, hasLength(2));

      hold.complete();
      expect(await first, '$perf/Evening loop');
      expect(await second, '$perf/Evening loop (2)');
      expect(drive.files, [
        for (final name in ['Evening loop (2)', 'Evening loop']) ...[
          '$perf/$name/master-001.wav',
          '$perf/$name/project.als',
          '$perf/$name/stems/wet/track0.wav',
        ],
      ]);
    });
  });

  group('after a cut', () {
    /// What a power cut between the two renames of a package Replace leaves:
    /// the old package aside with its target list, the new one staged, no
    /// package under its name.
    void cutMidSwap() {
      onDrive('$aside/Evening loop/old.wav', fill: 7);
      File(
        '${drive.mount}/$perf/${StorageRepository.exportStagingPrefix}Evening loop.old/'
        '${DriveExport.targetsName}',
      ).writeAsStringSync('Evening loop');
      onDrive('$staging/Evening loop/new.wav', fill: 8);
    }

    test('the next export into the folder puts the old package back first, '
        'and a Replace of another package leaves it alone', () async {
      cutMidSwap();

      await run(
        const DriveExportPlan(
          name: 'Other',
          folder: perf,
          package: true,
          files: [],
        ).withFile(source('other/master.wav')),
        policy: ConflictPolicy.replace,
      );

      expect(driveBytes(), {
        '$perf/Evening loop/old.wav': [7],
        '$perf/Other/master.wav': [1, 1, 1, 1],
      });
    });

    test('a cut after a swap was committed only loses its aside, and a '
        'loose rename that was half done is undone', () async {
      // Committed: no target list left in the aside.
      onDrive(
        '$perf/${StorageRepository.exportStagingPrefix}Done.old/Done/old.wav',
      );
      onDrive('$perf/Done/new.wav', fill: 3);
      // Half done: Part 001 placed, Part 002 still staged, both old aside.
      for (var i = 1; i <= 2; i++) {
        onDrive('$aside/Evening loop · Part 00$i.wav', fill: i);
      }
      File(
        '${drive.mount}/$perf/${StorageRepository.exportStagingPrefix}Evening loop.old/'
        '${DriveExport.targetsName}',
      ).writeAsStringSync(
        'Evening loop · Part 001.wav\nEvening loop · Part 002.wav',
      );
      onDrive('$perf/Evening loop · Part 001.wav', fill: 5);
      onDrive('$staging/Evening loop · Part 002.wav', fill: 5);
      // An older build's staging.
      onDrive('$perf/.segno-export/stale.wav');

      DriveExport(drive, FakeStorageIo()).recoverFolder('${drive.mount}/$perf');

      expect(driveBytes(), {
        '$perf/Done/new.wav': [3],
        '$perf/Evening loop · Part 001.wav': [1],
        '$perf/Evening loop · Part 002.wav': [2],
      });
    });
  });

  test(
    'a drive gone before the lease fails typed, with nothing copied',
    () async {
      await expectLater(
        drive.exportToDrive(
          parts(1),
          generation: drive.generation + 1,
          policy: ConflictPolicy.ask,
          purpose: WritePurpose.export,
        ),
        throwsA(isA<StorageVolumeLost>()),
      );
      expect(drive.copies, isEmpty);
    },
  );
}

extension on DriveExportPlan {
  DriveExportPlan withFile(String path) => DriveExportPlan(
    name: name,
    folder: folder,
    package: package,
    files: [DriveExportFile(path, 'master.wav')],
  );
}

/// Stands for the process stopping: no handler of the export's catches it
/// as a filesystem failure.
class _Cut implements Exception {
  const new();
}
