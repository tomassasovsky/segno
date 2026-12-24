import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/fake_storage_io.dart';
import '../../helpers/test_log.dart';

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockSessionRepository extends Mock implements SessionRepository;

/// Sessions > USB (#1178 Part 8, pen section 34): Back up to USB through
/// the port and the guard table, and Restore to Library.
void main() {
  late Directory temp;
  late String bundle;
  late FakeDrive drive;
  late GuardRegistry guards;
  late SessionRepository sessions;
  late PedalRepository pedal;
  final endedAway = <bool>[];

  const id = 's-20261006-120000';
  const files = [
    'mixdown.wav',
    'track0_lane0_L0.wav',
    'track1_lane0_L0.wav',
    'session.json',
  ];

  setUp(() {
    endedAway.clear();
    temp = Directory.systemTemp.createTempSync('segno_library_backup');
    bundle = '${temp.path}/sessions/$id';
    for (final (i, f) in files.indexed) {
      File('$bundle/$f')
        ..createSync(recursive: true)
        ..writeAsBytesSync([i, i]);
    }
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb', storageIo: FakeStorageIo());
    guards = GuardRegistry();
    sessions = _MockSessionRepository();
    when(() => sessions.readPreview(any())).thenAnswer(
      (call) async => SessionPreview(
        summary: SessionSummary(
          id: call.positionalArguments.first as String,
          name: 'Evening loop',
        ),
        tracks: const [],
        fxCount: 0,
        sampleRate: 48000,
      ),
    );
    when(() => sessions.bundlePathOf(id)).thenAnswer((_) async => bundle);
    when(() => sessions.bundleFiles(id)).thenAnswer((_) async => files);
    when(() => sessions.listBackups(any())).thenReturn(const []);
    pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
  });

  tearDown(() async {
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  Future<LibraryCubit> selected({StorageRepository? storage}) async {
    final cubit = LibraryCubit(
      log: silentLog,
      sessions: sessions,
      storage: storage ?? drive,
      pedal: pedal,
      guards: guards,
      onRestoreEndedAway: ({required restored}) => endedAway.add(restored),
    );
    addTearDown(cubit.close);
    await cubit.select(id);
    return cubit;
  }

  Future<void> backUp(LibraryCubit cubit) => cubit.backUp(
    id: id,
    name: 'Evening loop',
    purpose: 'Backing up Evening loop',
  );

  /// A backup of [id] already on the drive, holding [fill].
  void existingBackup(String dir, {int fill = 9}) =>
      File('${drive.mount}/Segno/Sessions/$dir/session.json')
        ..createSync(recursive: true)
        ..writeAsBytesSync([fill]);

  group('Back up to USB', () {
    test('copies every bundle file once into the hidden staging directory '
        'under a named lease and a transfer guard, then renames it into '
        'place', () async {
      final cubit = await selected();
      final heldDuring = <List<ActiveOperation>>[];
      final saveRefusedDuring = <bool>[];
      drive.beforeCopy = (_) {
        heldDuring.add(guards.active);
        saveRefusedDuring.add(
          guards
              .blockers(
                GuardKind.sessionWrite,
                GuardScope.internal(item: bundle),
              )
              .isNotEmpty,
        );
      };

      await backUp(cubit);

      expect(drive.leasePurposes, [WritePurpose.backup]);
      expect(drive.copies.map((c) => (c.relativePath, c.policy)), [
        for (final f in files)
          (
            'Segno/Sessions/${StorageRepository.exportStagingPrefix}$id/$id/$f',
            ConflictPolicy.replace,
          ),
      ]);
      expect(drive.files, [
        for (final f in [...files]..sort()) 'Segno/Sessions/$id/$f',
      ]);
      expect(
        File('${drive.mount}/Segno/Sessions/$id/track1_lane0_L0.wav')
            .readAsBytesSync(),
        [2, 2],
      );
      expect(heldDuring.first, [
        ActiveOperation(
          kind: GuardKind.transfer,
          scope: GuardScope.removable(
            drive.generation,
            item: 'Segno/Sessions/$id',
          ),
          purpose: 'Backing up Evening loop',
        ),
        ActiveOperation(
          kind: GuardKind.transfer,
          scope: GuardScope.internal(item: bundle),
          purpose: 'Backing up Evening loop',
        ),
      ]);
      // A save of the session waits for the copy, and no longer after it.
      expect(saveRefusedDuring, everyElement(isTrue));
      expect(
        guards.blockers(
          GuardKind.sessionWrite,
          GuardScope.internal(item: bundle),
        ),
        isEmpty,
      );
      expect(guards.active, isEmpty);
      expect(
        cubit.state.backup,
        const LibraryBackupDone(id: id, name: 'Evening loop', generation: 3),
      );
    });

    test('reports its progress inline while it copies', () async {
      final cubit = await selected();
      final seen = <double>[];
      final sub = cubit.stream.listen((s) {
        if (s.backup case LibraryBackupRunning(:final fraction)) {
          seen.add(fraction);
        }
      });
      addTearDown(sub.cancel);

      await backUp(cubit);
      await pumpEventQueue();

      expect(seen, [0, 0.25, 0.5, 0.75, 1]);
    });

    test('a backup already on the drive asks first, writing nothing; Keep '
        'both lands beside it', () async {
      existingBackup(id);
      final cubit = await selected();

      await backUp(cubit);

      expect(
        cubit.state.backup,
        const LibraryBackupConflict(id: id, name: 'Evening loop'),
      );
      expect(drive.copies, isEmpty);

      await cubit.resolveBackupConflict(ConflictPolicy.keepBoth);

      expect(drive.files, contains('Segno/Sessions/$id (2)/session.json'));
      expect(
        File('${drive.mount}/Segno/Sessions/$id/session.json')
            .readAsBytesSync(),
        [9],
      );
    });

    test('Cancel on the question leaves everything as it was', () async {
      existingBackup(id);
      final cubit = await selected();
      await backUp(cubit);

      cubit.cancelBackup();

      expect(cubit.state.backup, isNull);
      expect(drive.files, ['Segno/Sessions/$id/session.json']);
    });

    test('Replace keeps the old backup when the new copy fails, and Retry '
        'replaces it once the copy lands', () async {
      existingBackup(id);
      final cubit = await selected();
      await backUp(cubit);
      drive
        ..failOnCopy = 3
        ..failure = const StorageFailure.volumeLost(3);

      await cubit.resolveBackupConflict(ConflictPolicy.replace);

      expect(
        cubit.state.backup,
        const LibraryBackupInterrupted(
          id: id,
          name: 'Evening loop',
          problem: LibraryBackupProblem.driveLost,
        ),
      );
      expect(drive.files, ['Segno/Sessions/$id/session.json']);
      expect(
        File('${drive.mount}/Segno/Sessions/$id/session.json')
            .readAsBytesSync(),
        [9],
      );

      drive.failOnCopy = null;
      await cubit.retryBackup();

      expect(drive.copies.last.policy, ConflictPolicy.replace);
      expect(drive.files, hasLength(files.length));
      expect(
        File('${drive.mount}/Segno/Sessions/$id/session.json')
            .readAsBytesSync(),
        [3, 3],
      );
      expect(cubit.state.backup, isA<LibraryBackupDone>());
    });

    for (final (failure, problem) in <(Exception, LibraryBackupProblem)>[
      (const StorageFailure.volumeLost(3), LibraryBackupProblem.driveLost),
      (const StorageFailure.full(), LibraryBackupProblem.full),
      (const StorageFailure.readOnly(), LibraryBackupProblem.readOnly),
      (const StorageFailure.io('bad sector'), LibraryBackupProblem.failed),
    ]) {
      test('$failure on the third file leaves nothing on the drive and '
          'reads ${problem.name}', () async {
        final cubit = await selected();
        drive
          ..failOnCopy = 3
          ..failure = failure;

        await backUp(cubit);

        expect(drive.files, isEmpty);
        expect(
          cubit.state.backup,
          isA<LibraryBackupInterrupted>().having(
            (b) => b.problem,
            'problem',
            problem,
          ),
        );
        expect(guards.active, isEmpty);
      });
    }

    test('Cancel between files removes what was placed', () async {
      final cubit = await selected();
      drive.beforeCopy = (n) {
        if (n == 2) cubit.cancelBackup();
      };

      await backUp(cubit);

      expect(drive.copies, hasLength(2));
      expect(drive.files, isEmpty);
      expect(cubit.state.backup, isNull);
    });

    group('with two drives (SEG-185)', () {
      late FakeDrive other;
      late FakeDrives both;
      late LibraryCubit cubit;

      setUp(() async {
        Directory('${temp.path}/usb2').createSync();
        other = FakeDrive(
          '${temp.path}/usb2',
          storageIo: FakeStorageIo(),
          generation: 4,
        );
        both = FakeDrives([drive, other]);
        cubit = await selected(storage: both);
      });

      tearDown(() => other.close());

      const asking = LibraryBackupChoosingDrive(id: id, name: 'Evening loop');

      test('the drive is asked for, and the backup goes there', () async {
        await backUp(cubit);
        expect(cubit.state.backup, asking);
        expect([...drive.copies, ...other.copies], isEmpty);

        await cubit.chooseBackupDrive(4);
        expect(cubit.state.backup, isA<LibraryBackupDone>());
        expect(other.files, hasLength(files.length));
        expect(drive.files, isEmpty);
      });

      test('Cancel backs nothing up', () async {
        await backUp(cubit);
        cubit.cancelBackup();
        expect(cubit.state.backup, isNull);
        expect([...drive.copies, ...other.copies], isEmpty);
      });

      test('a chosen drive that is gone is an interruption, and the other '
          'one gets nothing unasked', () async {
        await backUp(cubit);
        other.present = false;
        await cubit.chooseBackupDrive(4);

        expect(
          cubit.state.backup,
          isA<LibraryBackupInterrupted>().having(
            (b) => b.problem,
            'problem',
            LibraryBackupProblem.driveLost,
          ),
        );
        expect(drive.copies, isEmpty);

        await cubit.retryBackup();
        expect(cubit.state.backup, asking);
        expect(drive.copies, isEmpty);
      });

      test('the Backups page reads the drive the backup went to', () async {
        both.announce();
        await pumpEventQueue();
        expect(cubit.state.backupsVolume?.generation, drive.generation);

        await backUp(cubit);
        await cubit.chooseBackupDrive(4);
        cubit.setLocation(LibraryLocation.usb);

        expect(cubit.state.backupsVolume?.generation, 4);
        verify(() => sessions.listBackups('${other.mount}/Segno/Sessions'));
      });

      test('the Backups page keeps its drive while a backup ends, and a '
          'selection does not follow to another drive', () async {
        both.announce();
        await pumpEventQueue();
        when(() => sessions.listBackups(any()))
            .thenReturn(const [SessionSummary(id: id, name: 'Evening loop')]);
        await backUp(cubit);
        cubit
          ..setLocation(LibraryLocation.usb)
          ..selectBackup(id);
        await cubit.chooseBackupDrive(4);
        expect(cubit.state.backup, isA<LibraryBackupDone>());
        expect(cubit.state.backupsVolume?.generation, drive.generation);
        expect(cubit.state.selectedBackup, id);

        cubit.showBackupsOn(4);
        expect(cubit.state.backupsVolume?.generation, 4);
        expect(cubit.state.selectedBackup, isNull);
      });

      test('a restore reads and holds the drive whose backups show', () async {
        both.announce();
        await pumpEventQueue();
        when(() => sessions.listBackups(any()))
            .thenReturn(const [SessionSummary(id: id, name: 'Evening loop')]);
        final hold = Completer<String>();
        when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
        cubit
          ..setLocation(LibraryLocation.usb)
          ..showBackupsOn(4)
          ..selectBackup(id);

        final running = cubit.restore();
        expect(other.held, [WritePurpose.restore]);
        expect(drive.held, isEmpty);
        hold.complete('s-restored');
        await running;

        expect(other.held, isEmpty);
        verify(() => sessions.restoreFrom('${other.mount}/Segno/Sessions/$id'))
            .called(1);
      });

      test('a retry asks when the only drive in is not the one the backup '
          'began on', () async {
        other.present = false;
        drive
          ..failOnCopy = 1
          ..failure = const StorageVolumeLost(3);
        await backUp(cubit);
        expect(cubit.state.backup, isA<LibraryBackupInterrupted>());

        drive.present = false;
        other.present = true;
        await cubit.retryBackup();
        expect(cubit.state.backup, asking);
        expect(other.copies, isEmpty);
      });

      group('of the open session', () {
        late List<String> order;
        late Future<bool> Function() save;

        setUp(() {
          order = [];
          save = () async {
            order.add('save');
            return true;
          };
          drive.beforeCopy = (_) => order.add('copy to 3');
          other.beforeCopy = (_) => order.add('copy to 4');
        });

        Future<void> backUpOpen() => cubit.backUp(
          id: id,
          name: 'Evening loop',
          purpose: 'Backing up',
          saveFirst: () => save(),
        );

        test('asks which drive, then saves once, then copies', () async {
          await backUpOpen();
          expect(cubit.state.backup, asking);
          expect(order, isEmpty);

          await cubit.chooseBackupDrive(4);
          expect(order, ['save', for (final _ in files) 'copy to 4']);
          expect(cubit.state.backup, isA<LibraryBackupDone>());
        });

        test('Cancel at the drives saves nothing', () async {
          await backUpOpen();
          cubit.cancelBackup();
          expect(order, isEmpty);
        });

        test('is not saved again by the name question, nor by a retry that '
            'asks for the drive again', () async {
          File('${other.mount}/Segno/Sessions/$id/session.json')
            ..createSync(recursive: true)
            ..writeAsBytesSync([9]);
          await backUpOpen();
          await cubit.chooseBackupDrive(4);
          expect(cubit.state.backup, isA<LibraryBackupConflict>());
          expect(order, ['save']);

          other
            ..failOnCopy = 1
            ..failure = const StorageFailure.full();
          await cubit.resolveBackupConflict(ConflictPolicy.replace);
          expect(cubit.state.backup, isA<LibraryBackupInterrupted>());

          await cubit.retryBackup();
          expect(cubit.state.backup, asking);
          await cubit.chooseBackupDrive(drive.generation);
          expect(cubit.state.backup, isA<LibraryBackupDone>());
          expect(order.where((o) => o == 'save'), hasLength(1));
          expect(order.first, 'save');
        });

        test('a second press or answer while it saves starts '
            'nothing', () async {
          final hold = Completer<bool>();
          save = () {
            order.add('save');
            return hold.future;
          };
          await backUpOpen();
          final running = cubit.chooseBackupDrive(4);
          await cubit.chooseBackupDrive(3);
          await backUpOpen();
          expect(order, ['save']);

          hold.complete(true);
          await running;
          expect(order, ['save', for (final _ in files) 'copy to 4']);
        });

        test('a save that fails copies nothing, and the next backup asks '
            'which drive again', () async {
          save = () async => false;
          await backUpOpen();
          await cubit.chooseBackupDrive(4);
          expect(order, isEmpty);
          expect(cubit.state.backup, isNull);

          await backUpOpen();
          expect(cubit.state.backup, asking);
        });
      });

      test('Replace answered about one drive never replaces on '
          'another', () async {
        existingBackup(id);
        File('${other.mount}/Segno/Sessions/$id/session.json')
          ..createSync(recursive: true)
          ..writeAsBytesSync([9]);
        await backUp(cubit);
        await cubit.chooseBackupDrive(4);
        other
          ..failOnCopy = 1
          ..failure = const StorageFailure.full();
        await cubit.resolveBackupConflict(ConflictPolicy.replace);
        expect(cubit.state.backup, isA<LibraryBackupInterrupted>());

        await cubit.retryBackup();
        expect(cubit.state.backup, asking);
        await cubit.chooseBackupDrive(drive.generation);

        expect(cubit.state.backup, isA<LibraryBackupConflict>());
        expect(
          File('${drive.mount}/Segno/Sessions/$id/session.json')
              .readAsBytesSync(),
          [9],
        );
      });
    });

    test('without a drive it asks for one, and Retry backs up once one is '
        'there', () async {
      drive.present = false;
      final cubit = await selected();

      await backUp(cubit);

      expect(
        cubit.state.backup,
        isA<LibraryBackupInterrupted>().having(
          (b) => b.problem,
          'problem',
          LibraryBackupProblem.noDrive,
        ),
      );
      drive.present = true;
      await cubit.retryBackup();
      expect(cubit.state.backup, isA<LibraryBackupDone>());
    });

    test('the open session is saved only once a drive is there to take it, '
        'and a save that fails backs nothing up', () async {
      drive.present = false;
      final cubit = await selected();
      var saves = 0;
      var saved = false;
      await cubit.backUp(
        id: id,
        name: 'Evening loop',
        purpose: 'Backing up',
        saveFirst: () async {
          saves++;
          return saved;
        },
      );
      expect(saves, 0);

      drive.present = true;
      await cubit.retryBackup();
      expect(saves, 1);
      expect(cubit.state.backup, isNot(isA<LibraryBackupDone>()));
      expect(drive.files, isEmpty);

      saved = true;
      await cubit.retryBackup();
      expect(saves, 2);
      expect(cubit.state.backup, isA<LibraryBackupDone>());
    });

    test('a read-only drive is refused before any copy', () async {
      drive.status = RemovableVolumeStatus.readOnly;
      final cubit = await selected();

      await backUp(cubit);

      expect(
        cubit.state.backup,
        isA<LibraryBackupInterrupted>().having(
          (b) => b.problem,
          'problem',
          LibraryBackupProblem.readOnly,
        ),
      );
      expect(drive.copies, isEmpty);
    });

    test('a file of 4 GiB for a FAT32 drive is refused before any copy, and '
        'says so (#1794)', () async {
      await drive.close();
      drive = FakeDrive(
        '${temp.path}/usb',
        storageIo: FakeStorageIo(),
        fsType: 'vfat',
      );
      // Sparse: 4 GiB long, nothing written.
      File('$bundle/${files.last}').openSync(mode: FileMode.write)
        ..truncateSync(1 << 32)
        ..closeSync();
      final cubit = await selected();

      await backUp(cubit);

      expect(
        cubit.state.backup,
        isA<LibraryBackupInterrupted>().having(
          (b) => b.problem,
          'problem',
          LibraryBackupProblem.tooLargeForDrive,
        ),
      );
      expect(drive.copies, isEmpty);
      expect(drive.files, isEmpty);
    });

    test('the guard table refuses it during a shutdown, naming it', () async {
      final restart = guards.enter(
        GuardKind.restart,
        const GuardScope.internal(),
        purpose: 'restart',
      );
      addTearDown(restart.release);
      final cubit = await selected();

      await backUp(cubit);

      expect(
        cubit.state.backup,
        const LibraryBackupInterrupted(
          id: id,
          name: 'Evening loop',
          problem: LibraryBackupProblem.busy,
          blockedBy: GuardKind.restart,
        ),
      );
      expect(drive.copies, isEmpty);
      expect(guards.active, [restart.operation]);
    });

    test('the storage repository refuses its lease, naming what holds the '
        'drive', () async {
      final cubit = await selected();
      drive.leaseRefusal = const StorageFailure.busy(GuardKind.capture);

      await backUp(cubit);

      expect(
        cubit.state.backup,
        const LibraryBackupInterrupted(
          id: id,
          name: 'Evening loop',
          problem: LibraryBackupProblem.busy,
          blockedBy: GuardKind.capture,
        ),
      );
      expect(drive.copies, isEmpty);
    });

    test('a second press while it runs is ignored', () async {
      final cubit = await selected();
      final hold = Completer<void>();
      drive.hold = hold;

      final first = backUp(cubit);
      await pumpEventQueue();
      await backUp(cubit);
      hold.complete();
      await first;

      expect(drive.leasePurposes, hasLength(1));
    });
  });

  group('the USB list', () {
    const backups = [
      SessionSummary(id: 's-a', name: 'Evening loop'),
      SessionSummary(id: 's-b', name: 'Acoustic set'),
    ];

    test("the USB location reads the drive's backups, and a drive change "
        'reads them again', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final cubit = await selected();

      cubit.setLocation(LibraryLocation.usb);

      expect(cubit.state.backups, backups);
      verify(() => sessions.listBackups('${drive.mount}/Segno/Sessions'))
          .called(1);

      cubit.selectBackup('s-b');
      drive.announce();
      await pumpEventQueue();
      verify(() => sessions.listBackups(any())).called(1);
      expect(cubit.state.selectedBackup, 's-b');

      when(() => sessions.listBackups(any())).thenReturn(const []);
      cubit.loadBackups();
      expect(cubit.state.selectedBackup, isNull);
    });

    test("reads the drive's free space for the Backups heading", () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      drive.spaceAnswer = (totalBytes: 64000000000, freeBytes: 28400000000);
      final cubit = await selected();

      cubit.setLocation(LibraryLocation.usb);
      await pumpEventQueue();

      expect(cubit.state.driveFreeBytes, 28400000000);
    });

    test('lists nothing without a readable drive', () async {
      drive.present = false;
      final cubit = await selected();

      cubit.setLocation(LibraryLocation.usb);

      expect(cubit.state.backups, isEmpty);
      verifyNever(() => sessions.listBackups(any()));
    });

    test('Restore to Library adds the backup and shows it selected in '
        'Internal', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      when(() => sessions.restoreFrom(any()))
          .thenAnswer((_) async => 's-restored');
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');

      await cubit.restore();

      verify(() => sessions.restoreFrom('${drive.mount}/Segno/Sessions/s-a'))
          .called(1);
      expect(cubit.state.location, LibraryLocation.internal);
      expect(cubit.state.restoredId, 's-restored');
      expect(cubit.state.selectedId, 's-restored');
      expect(cubit.state.preview?.summary.id, 's-restored');
    });

    for (final (refusal, error) in <(Object, LibraryRestoreError)>[
      (
        const GuardRefused(wants: GuardKind.sessionWrite, blockers: []),
        LibraryRestoreError.busy,
      ),
      (const FileSystemException('gone'), LibraryRestoreError.failed),
    ]) {
      test('a restore that throws $refusal reads ${error.name} and stays on '
          'the drive', () async {
        when(() => sessions.listBackups(any())).thenReturn(backups);
        when(() => sessions.restoreFrom(any())).thenThrow(refusal);
        final cubit = await selected();
        cubit
          ..setLocation(LibraryLocation.usb)
          ..selectBackup('s-a');

        await cubit.restore();

        expect(cubit.state.restoreError, error);
        expect(cubit.state.restoring, isNull);
        expect(cubit.state.location, LibraryLocation.usb);

        cubit.selectBackup('s-b');
        expect(cubit.state.restoreError, isNull);
      });
    }

    test('a second press while a restore runs is ignored', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final hold = Completer<String>();
      when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');

      final first = cubit.restore();
      await pumpEventQueue();
      cubit.selectBackup('s-b');
      final second = cubit.restore();
      hold.complete('s-restored');
      await first;
      await second;

      verify(() => sessions.restoreFrom(any())).called(1);
    });

    test('names the backup while its restore runs, through a cleared '
        'selection, and drops it at the end', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final hold = Completer<String>();
      when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');
      expect(cubit.state.restoring, isNull);

      final running = cubit.restore();
      expect(cubit.state.restoring, 'Evening loop');
      cubit.clearSelection();
      expect(cubit.state.restoring, 'Evening loop');
      hold.complete('s-restored');
      await running;

      expect(cubit.state.restoring, isNull);
    });

    test('a restore that lands after the player left the USB list keeps '
        'their selection', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final hold = Completer<String>();
      when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');

      final running = cubit.restore();
      cubit.setLocation(LibraryLocation.internal);
      hold.complete('s-restored');
      await running;

      expect(cubit.state.restoredId, 's-restored');
      expect(cubit.state.selectedId, id);
    });

    test('holds the drive while it copies, and lets it go', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final hold = Completer<String>();
      when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');
      final running = cubit.restore();
      expect(drive.held, [WritePurpose.restore]);
      hold.completeError(const FileSystemException('gone'));
      await running;

      expect(drive.held, isEmpty);
      expect(cubit.state.restoreError, LibraryRestoreError.failed);
      expect(endedAway, isEmpty);
    });

    test('a drive being ejected refuses it, and says so', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');
      drive.leaseRefusal = const StorageFailure.busy(GuardKind.eject);

      await cubit.restore();

      expect(cubit.state.restoreError, LibraryRestoreError.busy);
      expect(cubit.state.restoreBlockedBy, GuardKind.eject);
      verifyNever(() => sessions.restoreFrom(any()));
    });

    for (final closed in [false, true]) {
      test(
        'a failure is told elsewhere when the '
        '${closed ? 'Library closed' : 'player left the USB list'}',
        () async {
          when(() => sessions.listBackups(any())).thenReturn(backups);
          final hold = Completer<String>();
          when(() => sessions.restoreFrom(any()))
              .thenAnswer((_) => hold.future);
          final cubit = await selected();
          cubit
            ..setLocation(LibraryLocation.usb)
            ..selectBackup('s-a');
          final running = cubit.restore();
          if (closed) {
            await cubit.close();
          } else {
            cubit.setLocation(LibraryLocation.internal);
          }
          hold.completeError(const FileSystemException('disk full'));
          await running;

          expect(endedAway, [false]);
        },
      );
    }

    test('lets the drive go before the restored session is read', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      when(() => sessions.restoreFrom(any()))
          .thenAnswer((_) async => 's-restored');
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');
      final heldAtRead = <bool>[];
      when(() => sessions.readPreview('s-restored')).thenAnswer((_) async {
        heldAtRead.add(drive.held.isNotEmpty);
        throw const FileSystemException('unread');
      });

      await cubit.restore();

      expect(heldAtRead, [false]);
    });

    test('a restore that lands after the Library closed is told', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final hold = Completer<String>();
      when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
      final cubit = await selected();
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');
      final running = cubit.restore();
      await cubit.close();
      hold.complete('s-restored');
      await running;

      expect(endedAway, [true]);
    });

    test('a Library opened while a restore runs shows it, refuses another '
        'and reads the session it adds', () async {
      when(() => sessions.listBackups(any())).thenReturn(backups);
      final hold = Completer<String>();
      when(() => sessions.runningRestore)
          .thenReturn((name: 'Evening loop', session: hold.future));
      final cubit = await selected();
      expect(cubit.state.restoring, 'Evening loop');
      cubit
        ..setLocation(LibraryLocation.usb)
        ..selectBackup('s-a');
      await cubit.restore();
      verifyNever(() => sessions.restoreFrom(any()));

      cubit.setLocation(LibraryLocation.internal);
      hold.complete('s-restored');
      await pumpEventQueue();
      expect(cubit.state.restoring, isNull);
      expect(cubit.state.restoredId, 's-restored');
      expect(cubit.state.selectedId, id);
    });

    test('Restore without a selection does nothing', () async {
      final cubit = await selected();
      cubit.setLocation(LibraryLocation.usb);

      await cubit.restore();

      verifyNever(() => sessions.restoreFrom(any()));
    });
  });
}
