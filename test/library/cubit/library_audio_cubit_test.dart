import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/library/cubit/library_audio_cubit.dart';
import 'package:segno/library/cubit/library_cubit.dart';
import 'package:segno/library/model/library_audio_item.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';
import 'package:usb_storage_client/usb_storage_client.dart';

import '../../helpers/fake_storage_io.dart';

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockFiles extends Mock implements BackingAssetStore;

/// A store that holds nothing.
BackingAssetStore _noFiles() {
  final files = _MockFiles();
  when(files.list).thenAnswer((_) async => []);
  return files;
}

class _MockSessions extends Mock implements SessionRepository;

/// A [FakeStorageIo] that reports every volume sync, so a test sees what
/// the stick and the export held at that moment.
class _RecordingStorageIo extends FakeStorageIo {
  new(this._onVolumeSync);

  final void Function(String path) _onVolumeSync;

  @override
  void syncVolume(String path) => _onVolumeSync(path);
}

const _mixdown = SessionMixdown(frames: 48000, sampleRate: 48000, bytes: 4);

void main() {
  late Directory temp;
  late String exports;
  late FakeDrive drive;
  late PerformanceRepository performance;
  late SessionRepository sessions;
  late List<String> dawWrites;
  late GuardRegistry guards;

  setUpAll(() {
    registerFallbackValue(
      const CaptureSummary(
        path: '',
        name: '',
        durationFrames: 0,
        sampleRate: 0,
        parts: [],
      ),
    );
  });

  setUp(() {
    temp = Directory.systemTemp.createTempSync('segno_audio_cubit');
    exports = '${temp.path}/exports';
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb', storageIo: FakeStorageIo());
    performance = _MockPerformance();
    when(() => performance.listeningParts(any())).thenAnswer(
      (call) => (call.positionalArguments.single as CaptureSummary).masterParts,
    );
    guards = GuardRegistry();
    when(() => performance.rendering).thenReturn(false);
    when(() => performance.stemsRendered(any())).thenReturn(true);
    sessions = _MockSessions();
    dawWrites = [];
    when(() => performance.listCaptures()).thenAnswer((_) async => []);
    when(() => performance.listSavedAudio()).thenAnswer((_) async => []);
    when(() => sessions.listSessions()).thenAnswer((_) async => []);
    when(() => sessions.mixdownOf(any())).thenAnswer((_) async => null);
    when(() => performance.readPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer((_) async => Float32List.fromList([0.5]));
    when(() => sessions.readMixdownPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer((_) async => Float32List.fromList([0.25]));
    when(() => sessions.stopAudition()).thenReturn(EngineResult.ok);
    when(() => sessions.auditionState()).thenReturn(const AuditionState());
    // A session export's scratch directory stays real, so the files the
    // export stubs write land in it and a test can see it deleted.
    when(() => sessions.createExportScratch())
        .thenAnswer((_) => temp.createTempSync('scratch').path);
    when(() => sessions.exportedFiles(any())).thenAnswer(
      (call) => [
        for (final entity in Directory(
          call.positionalArguments.single as String,
        ).listSync())
          if (entity is File) entity.uri.pathSegments.last,
      ]..sort(),
    );
    when(() => sessions.deleteExportScratch(any())).thenAnswer(
      (call) =>
          Directory(call.positionalArguments.single as String)
              .deleteSync(recursive: true),
    );
  });

  tearDown(() async {
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  LibraryAudioCubit build({
    DawProjectWriter? dawProject,
    StorageRepository? storage,
  }) => LibraryAudioCubit(
    performance: performance,
    sessions: sessions,
    storage: storage ?? drive,
    files: _noFiles(),
    guards: guards,
    previewPoll: const Duration(milliseconds: 1),
    dawProject:
        dawProject ??
        (dir) async {
          dawWrites.add(dir);
          File('$dir/project.als').writeAsBytesSync([7]);
          return null;
        },
  );

  /// A finished take named [name] with [parts] main-output parts on disk.
  CaptureSummary take(String name, {int parts = 1, bool recovered = false}) {
    final dir = '$exports/$name';
    final list = <CapturePart>[];
    for (var i = 1; i <= parts; i++) {
      final file = 'master-00$i.wav';
      File('$dir/$file')
        ..createSync(recursive: true)
        ..writeAsBytesSync([i, i]);
      list.add(
        CapturePart(stream: 0, index: i, file: file, frames: 24000, bytes: 2),
      );
    }
    return CaptureSummary(
      path: dir,
      name: name,
      durationFrames: 24000 * parts,
      sampleRate: 48000,
      recovered: recovered,
      parts: list,
    );
  }

  /// The Audio tab over [captures], the first one selected.
  Future<LibraryAudioCubit> withRecordings(
    List<CaptureSummary> captures, {
    DawProjectWriter? dawProject,
  }) async {
    when(() => performance.listCaptures()).thenAnswer((_) async => captures);
    final cubit = build(dawProject: dawProject);
    addTearDown(cubit.close);
    await cubit.load();
    await cubit.select(cubit.state.items.first);
    return cubit;
  }

  Future<LibraryAudioCubit> withRecording(
    CaptureSummary capture, {
    DawProjectWriter? dawProject,
  }) => withRecordings([capture], dawProject: dawProject);

  /// Why the selected item's copy failed.
  LibraryAudioError? failureOf(LibraryAudioCubit cubit) =>
      switch (cubit.state.selectedExport) {
        LibraryExportFailed(:final error) => error,
        _ => null,
      };

  /// Waits for the preview poll to end the preview. It needs five ticks of
  /// a 1 ms periodic timer, and a loaded runner can stall the event loop past
  /// any fixed delay, so this waits on the state with a generous deadline.
  Future<void> untilPreviewEnds(LibraryAudioCubit cubit) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (cubit.state.preview != null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  Future<LibraryAudioCubit> withSession(String id, String name) async {
    when(() => sessions.listSessions())
        .thenAnswer((_) async => [SessionSummary(id: id, name: name)]);
    when(() => sessions.mixdownOf(id)).thenAnswer((_) async => _mixdown);
    final cubit = build();
    addTearDown(cubit.close);
    await cubit.load();
    cubit.openFolder(LibraryAudioFolder.sessions);
    await cubit.select(cubit.state.items.single);
    return cubit;
  }

  group('the folders', () {
    test('lists every finished take, recovered ones too, and the sessions '
        'that have a mixdown', () async {
      final a = take('perf-a');
      final b = take('perf-b', recovered: true);
      when(() => performance.listCaptures()).thenAnswer((_) async => [a, b]);
      when(() => sessions.listSessions()).thenAnswer(
        (_) async => const [
          SessionSummary(id: 's-a', name: 'Gig'),
          SessionSummary(id: 's-b', name: 'Empty'),
          SessionSummary(id: 's-c', name: 'Broken', unreadable: true),
        ],
      );
      when(() => sessions.mixdownOf('s-a')).thenAnswer((_) async => _mixdown);
      final cubit = build();
      addTearDown(cubit.close);

      await cubit.load();

      expect(cubit.state.loaded, isTrue);
      expect(cubit.state.folder, LibraryAudioFolder.performances);
      expect(cubit.state.items.map((i) => i.name), ['perf-a', 'perf-b']);
      cubit.openFolder(LibraryAudioFolder.sessions);
      expect(cubit.state.items.map((i) => i.name), ['Gig']);
      verifyNever(() => sessions.mixdownOf('s-c'));
    });

    test('a listing that fails says so and shows nothing old, and the next '
        'read clears it', () async {
      final cubit = await withRecording(take('perf-a'));
      when(() => performance.listCaptures())
          .thenThrow(const FileSystemException());

      await cubit.load();

      expect(cubit.state.loadFailed, isTrue);
      expect(cubit.state.recordings, isEmpty);
      expect(cubit.state.selectedKey, isNull);

      when(() => performance.listCaptures())
          .thenAnswer((_) async => [take('perf-a')]);
      await cubit.load();

      expect(cubit.state.loadFailed, isFalse);
      expect(cubit.state.recordings, hasLength(1));
    });

    test('a mixdown that does not read fails only its own list', () async {
      when(() => performance.listCaptures())
          .thenAnswer((_) async => [take('perf-a')]);
      when(
        () => sessions.listSessions(),
      ).thenAnswer((_) async => const [SessionSummary(id: 's-a', name: 'Gig')]);
      when(() => sessions.mixdownOf(any()))
          .thenThrow(const FileSystemException());
      final cubit = build();
      addTearDown(cubit.close);

      await cubit.load();

      expect(cubit.state.failedFolders, {LibraryAudioFolder.sessions});
      expect(cubit.state.loadFailed, isFalse);
      expect(cubit.state.recordings, hasLength(1));

      cubit.openFolder(LibraryAudioFolder.sessions);
      expect(cubit.state.loadFailed, isTrue);
    });

    test('saved audio that does not read fails only its own list', () async {
      when(() => performance.listSavedAudio())
          .thenThrow(const FileSystemException());
      final cubit = await withRecording(take('perf-a'));

      expect(cubit.state.failedFolders, {LibraryAudioFolder.saved});
      expect(cubit.state.loadFailed, isFalse);
      expect(cubit.state.recordings, hasLength(1));
    });

    test('search filters the open folder by name', () async {
      final cubit = await withRecording(take('Evening loop'));
      cubit.search('even');
      expect(cubit.state.items, hasLength(1));
      cubit.search('nothing');
      expect(cubit.state.items, isEmpty);
      expect(cubit.state.selected, isNull);
    });

    test('a reload keeps a selection that is still there, and drops one '
        'that is gone', () async {
      final cubit = await withRecording(take('perf-a'));
      await cubit.load();
      expect(cubit.state.selectedKey, '$exports/perf-a');

      when(() => performance.listCaptures()).thenAnswer((_) async => []);
      await cubit.load();
      expect(cubit.state.selectedKey, isNull);
    });
  });

  group('the waveform', () {
    test("a recording's comes from its parts, a mixdown's from the "
        'session', () async {
      final recording = await withRecording(take('perf-a'));
      expect(recording.state.peaks, [0.5]);

      final session = await withSession('s-a', 'Gig');
      expect(session.state.peaks, [0.25]);
    });

    test('none when it does not read', () async {
      when(() => performance.readPeaks(any(), buckets: any(named: 'buckets')))
          .thenThrow(StateError('no'));
      final cubit = await withRecording(take('perf-a'));
      expect(cubit.state.peaks, isNull);
    });
  });

  group('Preview', () {
    test("plays a recording's first part, polls it, and stops", () async {
      final capture = take('perf-a');
      when(
        () => performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(
          result: EngineResult.ok,
          frames: 4800,
          rate: 48000,
          sourceRate: 48000,
        ),
      );
      when(() => sessions.auditionState())
          .thenReturn(const AuditionState(frames: 4800, position: 960));
      final cubit = await withRecording(capture);

      await cubit.preview();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(cubit.state.preview?.key, capture.path);
      expect(cubit.state.preview?.position, 960);
      verify(
        () => performance.startAudition(
          capture,
          stillWanted: any(named: 'stillWanted'),
        ),
      ).called(1);

      await cubit.preview();
      expect(cubit.state.preview, isNull);
      verify(() => sessions.stopAudition()).called(1);
    });

    test('ends when the engine ends it', () async {
      when(
        () => sessions.startAudition(
          's-a',
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(
          result: EngineResult.ok,
          frames: 4800,
          rate: 48000,
          sourceRate: 48000,
        ),
      );
      final cubit = await withSession('s-a', 'Gig');

      await cubit.preview();
      expect(cubit.state.preview, isNotNull);
      await untilPreviewEnds(cubit);

      expect(cubit.state.preview, isNull);
    });

    test('a refusal is kept with its reason', () async {
      when(
        () => performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(result: EngineResult.alreadyRunning),
      );
      final cubit = await withRecording(take('perf-a'));

      await cubit.preview();

      expect(cubit.state.previewRefusal, LibraryListenRefusal.performanceArmed);
      expect(cubit.state.preview, isNull);

      cubit.dismissListenRefusal();
      expect(cubit.state.previewRefusal, isNull);
    });

    test('a new selection and the close stop it', () async {
      when(
        () => performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(
          result: EngineResult.ok,
          frames: 4800,
          rate: 48000,
          sourceRate: 48000,
        ),
      );
      when(() => sessions.auditionState())
          .thenReturn(const AuditionState(frames: 4800));
      final cubit = await withRecording(take('perf-a'));
      await cubit.preview();

      cubit.openFolder(LibraryAudioFolder.sessions);
      expect(cubit.state.preview, isNull);

      cubit.openFolder(LibraryAudioFolder.performances);
      await cubit.select(cubit.state.items.single);
      await cubit.preview();
      await cubit.close();
      verify(() => sessions.stopAudition()).called(2);
    });
  });

  group('Export to USB', () {
    test('reaches the drive the USB helper mounted, through the storage '
        'repository, past an unsupported whole-disk record (#1790)', () async {
      // The console's own stick: an ISO image's whole-disk signature on sda
      // that the helper refuses, and the FAT partition it mounts.
      final mount = '${temp.path}/3-SANDISK';
      Directory(mount).createSync();
      RemovableVolumeRecord record(
        int generation,
        String kname,
        String fsType,
        RemovableVolumeRecordStatus status, {
        String? mountPoint,
      }) => RemovableVolumeRecord(
        generation: generation,
        kname: kname,
        fingerprint: 'SanDisk_Cruzer_Glide-$kname',
        label: kname == 'sda' ? 'ISOIMAGE' : 'SANDISK',
        fsType: fsType,
        mountPoint: mountPoint,
        sizeBytes: 15669919744,
        status: status,
        readOnly: false,
      );
      final client = FakeUsbStorageClient(
        initial: [
          record(2, 'sda', 'iso9660', RemovableVolumeRecordStatus.unsupported),
          record(
            3,
            'sda1',
            'vfat',
            RemovableVolumeRecordStatus.mounted,
            mountPoint: mount,
          ),
        ],
      );
      final storage = StorageRepository(
        client: client,
        exportsRoot: () async => exports,
        volumeSpace: (_) => null,
        guards: guards,
        storageIo: FakeStorageIo(),
      );
      addTearDown(() async {
        await storage.dispose();
        await client.dispose();
      });
      await storage.volumes.firstWhere((v) => v.isNotEmpty);
      final capture = take('Evening loop');
      when(() => performance.listCaptures()).thenAnswer((_) async => [capture]);
      final cubit = LibraryAudioCubit(
        performance: performance,
        sessions: sessions,
        storage: storage,
        files: _noFiles(),
        guards: guards,
      );
      addTearDown(cubit.close);
      await cubit.load();
      cubit.openFolder(LibraryAudioFolder.performances);
      await cubit.select(cubit.state.items.single);

      await cubit.export(
        LibraryAudioExportKind.recording,
        purpose: 'Exporting Evening loop',
      );

      expect(
        cubit.state.export,
        LibraryExportDone(
          '$exports/Evening loop',
          generation: 3,
          drive: 'SANDISK',
          folder: 'Performances',
        ),
      );
      expect(
        File('$mount/Segno/Performances/Evening loop.wav').readAsBytesSync(),
        [1, 1],
      );
      expect(storage.leases, isEmpty);
    });

    test('a recording is exported from its listening copy, part by '
        'part', () async {
      final capture = take('Evening loop', parts: 2);
      final copy = <CapturePart>[];
      for (final part in capture.parts) {
        final file = 'listening/${part.file}';
        File('${capture.path}/$file')
          ..createSync(recursive: true)
          ..writeAsBytesSync([part.index + 5]);
        copy.add(
          CapturePart(
            stream: 0,
            index: part.index,
            file: file,
            frames: part.frames,
            bytes: 1,
          ),
        );
      }
      when(() => performance.listeningParts(capture)).thenReturn(copy);
      when(() => performance.listCaptures()).thenAnswer((_) async => [capture]);
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.load();
      cubit.openFolder(LibraryAudioFolder.performances);
      await cubit.select(cubit.state.items.single);

      await cubit.export(
        LibraryAudioExportKind.recording,
        purpose: 'Exporting Evening loop',
      );

      final folder = '${drive.mount}/Segno/Performances';
      expect(
        [
          for (final part in ['001', '002'])
            File('$folder/Evening loop · Part $part.wav').readAsBytesSync(),
        ],
        [
          [6],
          [7],
        ],
      );
    });

    test('Done comes only after every file was fsynced and the '
        'volume holding the placed package was synced (#1797)', () async {
      final mount = '${temp.path}/3-SANDISK';
      Directory(mount).createSync();
      final client = FakeUsbStorageClient(
        initial: [
          RemovableVolumeRecord(
            generation: 3,
            kname: 'sda1',
            fingerprint: 'SanDisk_Cruzer_Glide-sda1',
            label: 'SANDISK',
            fsType: 'vfat',
            mountPoint: mount,
            sizeBytes: 15669919744,
            status: RemovableVolumeRecordStatus.mounted,
            readOnly: false,
          ),
        ],
      );
      late LibraryAudioCubit cubit;
      final events = <String>[];
      List<String> onStick() => [
        for (final e in Directory(mount).listSync(recursive: true))
          if (e is File) e.path.substring(mount.length + 1),
      ]..sort();
      final io = _RecordingStorageIo(
        (path) => events.add(
          'volume sync $path: ${cubit.state.export.runtimeType}, '
          '${onStick().join(', ')}',
        ),
      );
      final storage = StorageRepository(
        client: client,
        exportsRoot: () async => exports,
        volumeSpace: (_) => null,
        guards: guards,
        storageIo: io,
        copyBytes: (source, part, abort) => StorageRepository.copyChunks(
          source,
          part,
          abort,
          sync: (file) async {
            events.add('fsync ${await file.length()} bytes');
            await file.flush();
          },
        ),
      );
      addTearDown(() async {
        await storage.dispose();
        await client.dispose();
      });
      await storage.volumes.firstWhere((v) => v.isNotEmpty);
      final capture = take('perf');
      for (final f in ['stems/wet/master.wav', 'project.als']) {
        File('${capture.path}/$f')
          ..createSync(recursive: true)
          ..writeAsBytesSync([1, 2, 3]);
      }
      when(() => performance.dawPackageFiles(any())).thenAnswer(
        (_) => ['master-001.wav', 'stems/wet/master.wav', 'project.als'],
      );
      when(() => performance.listCaptures()).thenAnswer((_) async => [capture]);
      cubit = LibraryAudioCubit(
        performance: performance,
        sessions: sessions,
        storage: storage,
        files: _noFiles(),
        guards: guards,
        dawProject: (_) async => null,
      );
      addTearDown(cubit.close);
      await cubit.load();
      cubit.openFolder(LibraryAudioFolder.performances);
      await cubit.select(cubit.state.items.single);

      await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

      const package = 'Segno/Performances/perf';
      expect(events.length, 7);
      // Each file: its bytes fsynced, then the volume synced after the
      // rename that names it.
      for (var i = 0; i < 3; i++) {
        expect(events[2 * i], startsWith('fsync '));
        expect(
          events[2 * i + 1],
          startsWith('volume sync $mount: LibraryExportRunning'),
        );
      }
      // Then once more after the swap: the package in place, no staging
      // left, and the export still running.
      expect(
        events.last,
        'volume sync $mount: LibraryExportRunning, '
        '$package/master-001.wav, $package/project.als, '
        '$package/stems/wet/master.wav',
      );
      expect(cubit.state.export, isA<LibraryExportDone>());
    });

    test('a one-part recording lands as one WAV, through one copy under a '
        'named lease', () async {
      final cubit = await withRecording(take('Evening loop'));

      await cubit.export(
        LibraryAudioExportKind.recording,
        purpose: 'Exporting Evening loop',
      );

      expect(drive.leasePurposes, [WritePurpose.export]);
      // Staged copies overwrite only the export's own staging.
      expect(drive.copies.single.policy, ConflictPolicy.replace);
      expect(drive.files, ['Segno/Performances/Evening loop.wav']);
      expect(
        cubit.state.export,
        LibraryExportDone(
          '$exports/Evening loop',
          generation: 3,
          drive: 'USB',
          folder: 'Performances',
        ),
      );
      cubit.dismissExport();
      expect(cubit.state.export, isNull);
    });

    test(
      'a multi-part take lands as consecutive files from its parts list',
      () async {
        final cubit = await withRecording(take('Evening loop', parts: 3));

        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

        expect(drive.files, [
          'Segno/Performances/Evening loop · Part 001.wav',
          'Segno/Performances/Evening loop · Part 002.wav',
          'Segno/Performances/Evening loop · Part 003.wav',
        ]);
        expect(
          File('${drive.mount}/Segno/Performances/Evening loop · Part 002.wav')
              .readAsBytesSync(),
          [2, 2],
        );
      },
    );

    test('the DAW package writes the project afresh, then copies the bundle '
        'as one directory', () async {
      final capture = take('Evening loop');
      when(() => performance.dawPackageFiles(any()))
          .thenAnswer((_) => ['master-001.wav', 'project.als']);
      final cubit = await withRecording(capture);

      await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

      expect(dawWrites, [capture.path]);
      expect(drive.files, [
        'Segno/Performances/Evening loop/master-001.wav',
        'Segno/Performances/Evening loop/project.als',
      ]);
      // A Live Project, which Live saves in place (#1837).
      final info = Directory(
        '${drive.mount}/Segno/Performances/Evening loop/Ableton Project Info',
      );
      expect(info.existsSync(), isTrue);
      expect(info.listSync(), isEmpty);
      expect(cubit.state.export, isA<LibraryExportDone>());

      // Written again for the next package: one an earlier version left
      // may be a set Live refuses.
      await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');
      expect(dawWrites, [capture.path, capture.path]);
    });

    test('a name already on the drive asks first, writing nothing, and '
        'Keep both writes beside it', () async {
      final cubit = await withRecording(take('Evening loop'));
      File('${drive.mount}/Segno/Performances/Evening loop.wav')
        ..createSync(recursive: true)
        ..writeAsBytesSync([9]);

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

      expect(
        cubit.state.export,
        LibraryExportConflict('$exports/Evening loop', name: 'Evening loop'),
      );
      expect(drive.copies, isEmpty);

      await cubit.resolveConflict(ConflictPolicy.keepBoth);

      expect(drive.files, [
        'Segno/Performances/Evening loop (2).wav',
        'Segno/Performances/Evening loop.wav',
      ]);
      expect(
        drive.copies.single.relativePath,
        endsWith('Evening loop (2).wav'),
      );
    });

    test('Replace writes over it; Cancel leaves it', () async {
      final cubit = await withRecording(take('Evening loop'));
      final there = File('${drive.mount}/Segno/Performances/Evening loop.wav')
        ..createSync(recursive: true)
        ..writeAsBytesSync([9]);

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      cubit.cancelExport();
      expect(cubit.state.export, isNull);
      await cubit.resolveConflict(ConflictPolicy.replace);
      expect(there.readAsBytesSync(), [9]);

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      await cubit.resolveConflict(ConflictPolicy.replace);
      expect(there.readAsBytesSync(), [1, 1]);
    });

    test('with no drive it asks for one, and Try again exports once one is '
        'there', () async {
      final cubit = await withRecording(take('Evening loop'));
      drive.present = false;

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      expect(
        cubit.state.export,
        LibraryExportNeedsDrive('$exports/Evening loop'),
      );

      await cubit.retryExport();
      expect(
        cubit.state.export,
        LibraryExportNeedsDrive('$exports/Evening loop'),
      );

      drive.present = true;
      await cubit.retryExport();
      expect(drive.files, ['Segno/Performances/Evening loop.wav']);
    });

    test('a read-only drive is reported on the line', () async {
      final cubit = await withRecording(take('Evening loop'));
      drive.status = RemovableVolumeStatus.readOnly;

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

      expect(failureOf(cubit), LibraryAudioError.readOnly);
      expect(drive.copies, isEmpty);
    });

    test('a lease the storage repository refuses reads as busy', () async {
      final cubit = await withRecording(take('Evening loop'));
      drive.leaseRefusal = const StorageFailure.busy(GuardKind.capture);

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

      expect(failureOf(cubit), LibraryAudioError.exportBusy);
      expect(drive.copies, isEmpty);
    });

    test('a full drive on the third file of a package removes the two '
        'already placed, and says so', () async {
      final capture = take('Evening loop', parts: 3);
      when(() => performance.dawPackageFiles(any())).thenAnswer(
        (_) => ['master-001.wav', 'master-002.wav', 'master-003.wav'],
      );
      final cubit = await withRecording(capture);
      drive
        ..failOnCopy = 3
        ..failure = const StorageFailure.full();

      await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

      expect(drive.copies, hasLength(3));
      expect(drive.files, isEmpty);
      expect(failureOf(cubit), LibraryAudioError.notEnoughSpace);
      expect(File('${capture.path}/master-003.wav').readAsBytesSync(), [3, 3]);
    });

    test('a file of 4 GiB for a FAT32 drive is refused before anything is '
        'written, and says so (#1794)', () async {
      await drive.close();
      drive = FakeDrive(
        '${temp.path}/usb',
        storageIo: FakeStorageIo(),
        fsType: 'vfat',
      );
      final capture = take('Evening loop');
      // Sparse: 4 GiB long, nothing written.
      final stem = File('${capture.path}/stems/wet/master.wav')
        ..createSync(recursive: true);
      stem.openSync(mode: FileMode.write)
        ..truncateSync(1 << 32)
        ..closeSync();
      when(() => performance.dawPackageFiles(any()))
          .thenAnswer((_) => ['master-001.wav', 'stems/wet/master.wav']);
      final cubit = await withRecording(capture);

      await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

      expect(drive.copies, isEmpty);
      expect(drive.files, isEmpty);
      expect(failureOf(cubit), LibraryAudioError.tooLargeForDrive);
    });

    test(
      'a drive lost part-way leaves no package and asks for the drive',
      () async {
        when(() => performance.dawPackageFiles(any()))
            .thenAnswer((_) => ['master-001.wav', 'master-002.wav']);
        final cubit = await withRecording(take('Evening loop', parts: 2));
        drive
          ..failOnCopy = 2
          ..failure = const StorageFailure.volumeLost(3);

        await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

        expect(drive.files, isEmpty);
        expect(
          cubit.state.export,
          LibraryExportNeedsDrive('$exports/Evening loop'),
        );
      },
    );

    test('any other failure is reported, with nothing left behind', () async {
      final cubit = await withRecording(take('Evening loop', parts: 2));
      drive.failOnCopy = 2;

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

      expect(drive.files, isEmpty);
      expect(failureOf(cubit), LibraryAudioError.exportFailed);
    });

    test('Cancel while it runs removes what it placed', () async {
      final cubit = await withRecording(take('Evening loop', parts: 3));
      drive.beforeCopy = (n) {
        if (n == 2) cubit.cancelExport();
      };

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

      expect(drive.copies, hasLength(2));
      expect(drive.files, isEmpty);
      expect(cubit.state.export, isNull);
      expect(cubit.state.error, isNull);
    });

    test('reports progress while it copies', () async {
      final cubit = await withRecording(take('Evening loop', parts: 2));
      final seen = <double>[];
      final sub = cubit.stream.listen((s) {
        if (s.export case LibraryExportRunning(:final fraction)) {
          seen.add(fraction);
        }
      });
      addTearDown(sub.cancel);

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      await pumpEventQueue();

      expect(seen, [0, 0.5, 1]);
    });

    test('one file reports how far into it the copy is, and Cancel is '
        'shown as taken until it stops', () async {
      final cubit = await withRecording(take('Evening loop'));
      final hold = Completer<void>();
      drive
        ..hold = hold
        ..heldAt = 1;

      final copying = cubit.export(
        LibraryAudioExportKind.recording,
        purpose: 'p',
      );
      await pumpEventQueue();
      LibraryExportRunning running({bool cancelling = false}) =>
          LibraryExportRunning(
            '$exports/Evening loop',
            name: 'Evening loop',
            drive: 'USB',
            generation: 3,
            fraction: 0.5,
            cancelling: cancelling,
          );
      expect(cubit.state.export, running());

      cubit.cancelExport();
      expect(cubit.state.export, running(cancelling: true));
      hold.complete();
      await copying;
      expect(cubit.state.export, isNull);
      expect(drive.files, isEmpty);
    });

    test('a copy stays with its take while another is selected, and only '
        'one runs', () async {
      final a = take('a');
      final b = take('b');
      final cubit = await withRecordings([a, b]);
      final hold = Completer<void>();
      drive.hold = hold;
      final copying = cubit.export(
        LibraryAudioExportKind.recording,
        purpose: 'p',
      );
      await pumpEventQueue();

      await cubit.select(cubit.state.items.last);
      expect(cubit.state.selectedExport, isNull);
      expect(cubit.state.otherRunning?.name, 'a');
      cubit.askWhatToCopy();
      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      expect(drive.copies, hasLength(1));

      await cubit.select(cubit.state.items.first);
      expect(cubit.state.selectedExport, isA<LibraryExportRunning>());
      expect(cubit.state.otherRunning, isNull);
      hold.complete();
      await copying;
      expect(cubit.state.selectedExport, isA<LibraryExportDone>());
    });

    test('a failure is dropped once the player has seen it and moves '
        'on', () async {
      final cubit = await withRecordings([take('a'), take('b')]);
      drive.failOnCopy = 1;
      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      expect(failureOf(cubit), LibraryAudioError.exportFailed);

      await cubit.select(cubit.state.items.last);
      expect(cubit.state.export, isNull);
    });

    group('with two drives (SEG-185)', () {
      late FakeDrive other;
      late FakeDrives both;
      late LibraryAudioCubit cubit;
      late String key;

      setUp(() async {
        Directory('${temp.path}/usb2').createSync();
        other = FakeDrive(
          '${temp.path}/usb2',
          storageIo: FakeStorageIo(),
          generation: 4,
          label: 'STUDIO',
        );
        both = FakeDrives([drive, other]);
        when(() => performance.listCaptures())
            .thenAnswer((_) async => [take('Evening loop')]);
        cubit = build(storage: both);
        await cubit.load();
        await cubit.select(cubit.state.items.first);
        key = cubit.state.selectedKey!;
      });

      tearDown(() async {
        await cubit.close();
        await other.close();
      });

      test('the drive is asked for first, and the copy goes there', () async {
        cubit.askWhatToCopy();
        expect(cubit.state.export, LibraryExportChoosingDrive(key));

        await cubit.chooseDrive(4);
        expect(cubit.state.export, LibraryExportChoosing(key, drive: 'STUDIO'));

        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
        expect(cubit.state.export, isA<LibraryExportDone>());
        expect(other.files, ['Segno/Performances/Evening loop.wav']);
        expect(drive.files, isEmpty);
      });

      test('a copy with no question of its own asks for the drive, and a '
          'taken name stays on it', () async {
        File('${other.mount}/Segno/Performances/Evening loop.wav')
          ..createSync(recursive: true)
          ..writeAsBytesSync([9]);
        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
        expect(cubit.state.export, LibraryExportChoosingDrive(key));
        expect([...drive.copies, ...other.copies], isEmpty);

        await cubit.chooseDrive(4);
        expect(cubit.state.export, isA<LibraryExportConflict>());
        await cubit.resolveConflict(ConflictPolicy.keepBoth);

        expect(other.files, hasLength(2));
        expect(drive.files, isEmpty);
      });

      test('the chosen drive pulled before the copy: the other one gets '
          'nothing unasked', () async {
        cubit.askWhatToCopy();
        await cubit.chooseDrive(4);
        other.present = false;
        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');

        expect(cubit.state.export, LibraryExportNeedsDrive(key));
        expect(drive.copies, isEmpty);

        // Only the other one is in: Try again asks about it.
        await cubit.retryExport();
        expect(cubit.state.export, LibraryExportChoosingDrive(key));
        expect(drive.copies, isEmpty);
        await cubit.chooseDrive(drive.generation);
        expect(cubit.state.export, isA<LibraryExportDone>());
        expect(drive.copies, hasLength(1));
      });

      test('Try again with only the chosen drive back in goes on', () async {
        cubit.askWhatToCopy();
        await cubit.chooseDrive(4);
        other.present = false;
        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
        other.present = true;
        drive.present = false;
        await cubit.retryExport();

        expect(cubit.state.export, isA<LibraryExportDone>());
        expect(other.copies, hasLength(1));
      });

      test('a second copy asks again', () async {
        cubit.askWhatToCopy();
        await cubit.chooseDrive(4);
        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
        cubit
          ..dismissExport()
          ..askWhatToCopy();
        expect(cubit.state.export, LibraryExportChoosingDrive(key));
      });

      test('a read-only drive is not one to choose', () async {
        drive.status = RemovableVolumeStatus.readOnly;
        cubit.askWhatToCopy();
        expect(cubit.state.export, LibraryExportChoosing(key, drive: 'STUDIO'));
      });
    });

    test('what to copy is asked only once a drive can take it', () async {
      final cubit = await withRecording(take('Evening loop'));
      final key = '$exports/Evening loop';
      drive.present = false;
      cubit.askWhatToCopy();
      expect(cubit.state.export, LibraryExportNeedsDrive(key));

      drive.present = true;
      await cubit.retryExport();
      expect(cubit.state.export, LibraryExportChoosing(key, drive: 'USB'));

      cubit.cancelExport();
      expect(cubit.state.export, isNull);
      drive.status = RemovableVolumeStatus.readOnly;
      cubit.askWhatToCopy();
      expect(failureOf(cubit), LibraryAudioError.readOnly);
    });

    test("a session's mixdown lands under Sessions, named safely for the "
        'drive', () async {
      when(() => sessions.exportMixdown('s-a', any())).thenAnswer((call) async {
        File(call.positionalArguments[1] as String).writeAsBytesSync([5]);
      });
      final cubit = await withSession('s-a', 'Gig: night?');

      await cubit.export(LibraryAudioExportKind.mixdown, purpose: 'p');

      expect(drive.files, ['Segno/Sessions/Gig- night-.wav']);
      final scratch =
          verify(() => sessions.exportMixdown('s-a', captureAny()))
                  .captured
                  .single
              as String;
      expect(File(scratch).existsSync(), isFalse);
      expect(
        cubit.state.export,
        const LibraryExportDone(
          'session:s-a',
          generation: 3,
          drive: 'USB',
          folder: 'Sessions',
        ),
      );
    });

    test("a session's stems land in one directory", () async {
      when(() => sessions.exportStems('s-a', any())).thenAnswer((call) async {
        final dir = call.positionalArguments[1] as String;
        File('$dir/track1_lane0_L0.wav').writeAsBytesSync([1]);
        File('$dir/track0_lane0_L0.wav').writeAsBytesSync([0]);
      });
      final cubit = await withSession('s-a', 'Gig');

      await cubit.export(LibraryAudioExportKind.stems, purpose: 'p');

      expect(drive.files, [
        'Segno/Sessions/Gig stems/track0_lane0_L0.wav',
        'Segno/Sessions/Gig stems/track1_lane0_L0.wav',
      ]);
    });
  });

  group('DAW project', () {
    test('writes it into the recording and says so', () async {
      final capture = take('perf-a');
      final cubit = await withRecording(capture);

      await cubit.writeProject();

      expect(dawWrites, [capture.path]);
      expect(cubit.state.dawProjectWritten, isTrue);
      verify(() => performance.listCaptures()).called(2);
    });

    test('a failed write is reported', () async {
      final cubit = await withRecording(
        take('perf-a'),
        dawProject: (_) async => throw const FileSystemException('full'),
      );

      await cubit.writeProject();

      expect(cubit.state.error, LibraryAudioError.dawProjectFailed);
      expect(cubit.state.dawProjectWritten, isFalse);
    });

    test('a take with no rendered stems renders them first (#1824)', () async {
      final capture = take('perf-old');
      when(() => performance.stemsRendered(capture.path)).thenReturn(false);
      when(
        () => performance.renderStems(
          capture.path,
          cancelled: any(named: 'cancelled'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((_) async => true);
      final cubit = await withRecording(capture);

      await cubit.writeProject();

      verify(
        () => performance.renderStems(
          capture.path,
          cancelled: any(named: 'cancelled'),
          onProgress: any(named: 'onProgress'),
        ),
      ).called(1);
      expect(dawWrites, [capture.path]);
      expect(cubit.state.dawProjectWritten, isTrue);
    });

    test('a render that fails is reported, and the project is left as it '
        'was', () async {
      final capture = take('perf-old');
      final project = File('${capture.path}/project.als')
        ..writeAsBytesSync([1, 2, 3]);
      when(() => performance.stemsRendered(capture.path)).thenReturn(false);
      when(
        () => performance.renderStems(
          capture.path,
          cancelled: any(named: 'cancelled'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((_) async => false);
      final cubit = await withRecording(capture);

      await cubit.writeProject();

      expect(cubit.state.error, LibraryAudioError.dawProjectFailed);
      expect(cubit.state.dawProjectWritten, isFalse);
      expect(dawWrites, isEmpty);
      expect(project.readAsBytesSync(), [1, 2, 3]);
    });

    group('while its stems render (SEG-186)', () {
      late CaptureSummary capture;
      late Completer<bool> render;
      late bool Function() cancelled;
      late void Function(double) onProgress;

      setUp(() {
        capture = take('perf-old');
        render = Completer<bool>();
        when(() => performance.stemsRendered(capture.path)).thenReturn(false);
        when(
          () => performance.renderStems(
            capture.path,
            cancelled: any(named: 'cancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((call) {
          cancelled = call.namedArguments[#cancelled] as bool Function();
          onProgress =
              call.namedArguments[#onProgress] as void Function(double);
          return render.future;
        });
      });

      test('shows how far it is, then says the project is saved', () async {
        final cubit = await withRecording(capture);
        final writing = cubit.writeProject();
        onProgress(0.4);

        expect(
          cubit.state.selectedExport,
          LibraryExportRunning(
            capture.path,
            name: 'perf-old',
            drive: null,
            fraction: 0.4,
          ),
        );

        render.complete(true);
        await writing;
        expect(cubit.state.export, isNull);
        expect(cubit.state.dawProjectWritten, isTrue);
      });

      test('Cancel writes no project and says nothing failed', () async {
        final cubit = await withRecording(capture);
        final writing = cubit.writeProject();
        expect(cancelled(), isFalse);
        cubit.cancelExport();
        expect(cancelled(), isTrue);

        render.complete(false);
        await writing;
        expect(cubit.state.export, isNull);
        expect(cubit.state.error, isNull);
        expect(dawWrites, isEmpty);
        expect(File('${capture.path}/project.als').existsSync(), isFalse);
      });

      test('a Cancel as the render ends still writes no project', () async {
        final cubit = await withRecording(capture);
        final writing = cubit.writeProject();
        cubit.cancelExport();
        render.complete(true);
        await writing;

        expect(dawWrites, isEmpty);
        expect(cubit.state.dawProjectWritten, isFalse);
      });

      test(
        'a render that fails gives the actions back with the reason',
        () async {
          final cubit = await withRecording(capture);
          final writing = cubit.writeProject();
          render.complete(false);
          await writing;

          expect(cubit.state.export, isNull);
          expect(cubit.state.error, LibraryAudioError.dawProjectFailed);
        },
      );

      test('Cancel is not offered while the project is written', () async {
        final written = Completer<String?>();
        final cubit = await withRecording(
          capture,
          dawProject: (_) => written.future,
        );
        final writing = cubit.writeProject();
        render.complete(true);
        await pumpEventQueue();

        expect(
          cubit.state.export,
          isA<LibraryExportRunning>().having(
            (e) => e.cancelling,
            'cancelling',
            isTrue,
          ),
        );
        written.complete(null);
        await writing;
        expect(cubit.state.export, isNull);
        expect(cubit.state.dawProjectWritten, isTrue);
      });

      test('it shows after a copy of the same take failed', () async {
        drive.spaceAnswer = const (totalBytes: 10, freeBytes: 0);
        final cubit = await withRecording(capture);
        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
        expect(cubit.state.export, isA<LibraryExportFailed>());

        final writing = cubit.writeProject();
        expect(cubit.state.export, isA<LibraryExportRunning>());
        render.complete(true);
        await writing;
      });

      test('a listing that fails meanwhile keeps it cancellable', () async {
        final cubit = await withRecording(capture);
        final writing = cubit.writeProject();
        when(() => performance.listCaptures())
            .thenThrow(const FileSystemException());
        await cubit.load();

        expect(cubit.state.selectedExport, isA<LibraryExportRunning>());
        expect(cubit.state.loadFailed, isFalse);
        cubit.cancelExport();
        render.complete(false);
        await writing;
        expect(dawWrites, isEmpty);
      });

      test('nothing else is copied or made meanwhile', () async {
        final cubit = await withRecording(capture);
        final writing = cubit.writeProject();

        await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
        await cubit.writeProject();

        expect(drive.copies, isEmpty);
        render.complete(true);
        await writing;
        expect(dawWrites, [capture.path]);
      });
    });

    group('the DAW package of a take with no rendered stems (#1824)', () {
      late CaptureSummary capture;

      setUp(() {
        capture = take('perf-old');
        File('${capture.path}/project.als').writeAsBytesSync([1, 2, 3]);
        when(() => performance.stemsRendered(capture.path)).thenReturn(false);
        when(() => performance.dawPackageFiles(any()))
            .thenAnswer((_) => ['master-001.wav', 'project.als']);
      });

      test('renders the stems first, its progress shown as the copy is, '
          'then writes and copies the package', () async {
        when(
          () => performance.renderStems(
            capture.path,
            cancelled: any(named: 'cancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((invocation) async {
          final onProgress =
              invocation.namedArguments[#onProgress] as void Function(double);
          onProgress(0.5);
          return true;
        });
        final cubit = await withRecording(capture);
        final fractions = <double>[];
        final sub = cubit.stream.listen((s) {
          if (s.export case LibraryExportRunning(:final fraction)) {
            fractions.add(fraction);
          }
        });
        addTearDown(sub.cancel);

        await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

        expect(fractions, contains(0.5));
        expect(dawWrites, [capture.path]);
        expect(cubit.state.export, isA<LibraryExportDone>());
      });

      test('a render that fails stops the export and leaves the project as '
          'it was', () async {
        when(
          () => performance.renderStems(
            capture.path,
            cancelled: any(named: 'cancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((_) async => false);
        final cubit = await withRecording(capture);

        await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

        expect(failureOf(cubit), LibraryAudioError.exportFailed);
        expect(dawWrites, isEmpty);
        expect(drive.copies, isEmpty);
        expect(File('${capture.path}/project.als').readAsBytesSync(), [
          1,
          2,
          3,
        ]);
      });

      test('a cancel during the render ends the export with nothing '
          'written', () async {
        late LibraryAudioCubit cubit;
        when(
          () => performance.renderStems(
            capture.path,
            cancelled: any(named: 'cancelled'),
            onProgress: any(named: 'onProgress'),
          ),
        ).thenAnswer((invocation) async {
          cubit.cancelExport();
          final cancelled =
              invocation.namedArguments[#cancelled] as bool Function();
          expect(cancelled(), isTrue);
          return false;
        });
        cubit = await withRecording(capture);

        await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');

        expect(cubit.state.export, isNull);
        expect(cubit.state.error, isNull);
        expect(dawWrites, isEmpty);
        expect(drive.copies, isEmpty);
      });
    });
  });

  group('Delete', () {
    test('deletes the recording and lists again', () async {
      final capture = take('perf-a');
      when(() => performance.deleteCapture(any())).thenAnswer((_) async {});
      final cubit = await withRecording(capture);
      when(() => performance.listCaptures()).thenAnswer((_) async => []);

      await cubit.deleteSelected();

      verify(() => performance.deleteCapture(capture)).called(1);
      expect(cubit.state.recordings, isEmpty);
      expect(cubit.state.selectedKey, isNull);
    });

    for (final (refusal, error) in <(Object, LibraryAudioError)>[
      (const PerformanceCaptureBusy(), LibraryAudioError.deleteBusy),
      (
        const GuardRefused(wants: GuardKind.sessionWrite, blockers: []),
        LibraryAudioError.deleteBusy,
      ),
      (const FileSystemException('denied'), LibraryAudioError.deleteFailed),
    ]) {
      test('$refusal is reported as ${error.name}', () async {
        when(() => performance.deleteCapture(any())).thenThrow(refusal);
        final cubit = await withRecording(take('perf-a'));

        await cubit.deleteSelected();

        expect(cubit.state.error, error);
        expect(cubit.state.recordings, hasLength(1));
      });
    }
  });

  group('Rename', () {
    test('the recording stays selected under its new name', () async {
      final capture = take('perf-a');
      final renamed = take('Encore');
      when(() => performance.renameCapture(any(), any()))
          .thenAnswer((_) async => renamed);
      final cubit = await withRecordings([capture, take('perf-b')]);

      await cubit.renameRecording(cubit.state.recordings.first, 'Encore');

      verify(() => performance.renameCapture(capture, 'Encore')).called(1);
      expect(cubit.state.selected, LibraryRecording(renamed));
      expect(cubit.state.recordings.map((r) => r.name), ['Encore', 'perf-b']);
      expect(cubit.state.renameProblem, isNull);
    });

    test('a search the new name does not match is cleared', () async {
      final renamed = take('Encore');
      when(() => performance.renameCapture(any(), any()))
          .thenAnswer((_) async => renamed);
      final cubit = await withRecording(take('perf-a'))
        ..search('perf');

      await cubit.renameRecording(cubit.state.recordings.first, 'Encore');

      expect(cubit.state.query, isEmpty);
      expect(cubit.state.selected, LibraryRecording(renamed));
    });

    test('a waveform still being read is read again under the new '
        'name', () async {
      final renamed = take('Encore');
      when(() => performance.renameCapture(any(), any()))
          .thenAnswer((_) async => renamed);
      final capture = take('perf-a');
      final cubit = await withRecording(capture);
      final old = Completer<Float32List?>();
      when(() => performance.readPeaks(capture, buckets: any(named: 'buckets')))
          .thenAnswer((_) => old.future);
      when(() => performance.readPeaks(renamed, buckets: any(named: 'buckets')))
          .thenAnswer((_) async => Float32List.fromList([0.5]));
      unawaited(cubit.select(LibraryRecording(capture)));

      await cubit.renameRecording(cubit.state.recordings.first, 'Encore');
      old.complete(null);
      await pumpEventQueue();

      expect(cubit.state.peaks, [0.5]);
    });

    test('a name with nothing usable never reaches the disk', () async {
      final cubit = await withRecording(take('perf-a'));

      await cubit.renameRecording(cubit.state.recordings.first, '!!!');

      expect(cubit.state.renameProblem, LibraryRenameProblem.invalid);
      verifyNever(() => performance.renameCapture(any(), any()));
    });

    test('a list being read when the take is renamed is read again', () async {
      final capture = take('perf-a');
      final renamed = take('Encore');
      when(() => performance.renameCapture(any(), any()))
          .thenAnswer((_) async => renamed);
      final cubit = await withRecording(capture);
      final old = Completer<List<CaptureSummary>>();
      when(() => performance.listCaptures()).thenAnswer((_) => old.future);
      final loading = cubit.load();

      await cubit.renameRecording(cubit.state.recordings.first, 'Encore');
      when(() => performance.listCaptures()).thenAnswer((_) async => [renamed]);
      old.complete([capture]);
      await loading;

      expect(cubit.state.recordings, [LibraryRecording(renamed)]);
      expect(cubit.state.selected, LibraryRecording(renamed));
    });

    test('a DAW project being written holds the take', () async {
      final capture = take('perf-a');
      final writing = Completer<List<DawTrack>>();
      final cubit = await withRecording(
        capture,
        dawProject: (_) => writing.future,
      );
      final wants = GuardScope.internal(item: capture.path);

      final done = cubit.writeProject();
      await pumpEventQueue();
      expect(guards.blockers(GuardKind.sessionWrite, wants), isNotEmpty);

      writing.complete(const []);
      await done;
      expect(guards.blockers(GuardKind.sessionWrite, wants), isEmpty);
    });

    for (final (refusal, problem) in <(Object, LibraryRenameProblem)>[
      // The take is not there any more.
      (ArgumentError('x'), LibraryRenameProblem.failed),
      (
        const PerformanceNameCollision(slug: 'Encore'),
        LibraryRenameProblem.taken,
      ),
      (const PerformanceCaptureBusy(), LibraryRenameProblem.busy),
      (
        const GuardRefused(wants: GuardKind.sessionWrite, blockers: []),
        LibraryRenameProblem.busy,
      ),
      (const FileSystemException('denied'), LibraryRenameProblem.failed),
    ]) {
      test('$refusal leaves it as it was and is ${problem.name}', () async {
        when(() => performance.renameCapture(any(), any())).thenThrow(refusal);
        final capture = take('perf-a');
        final cubit = await withRecording(capture);

        await cubit.renameRecording(cubit.state.recordings.first, 'Encore');

        expect(cubit.state.renameProblem, problem);
        expect(cubit.state.selected, LibraryRecording(capture));
        expect(cubit.state.error, isNull);
      });
    }
  });

  group('review fixes (#1265)', () {
    test('an export holds the take, so its Delete waits and says for what, '
        'even in a Library opened later', () async {
      final capture = take('Evening loop', parts: 2);
      final cubit = await withRecording(capture);
      final hold = Completer<void>();
      drive.hold = hold;

      final exporting = cubit.export(
        LibraryAudioExportKind.recording,
        purpose: 'Exporting Evening loop',
      );
      await pumpEventQueue();
      expect(
        guards
            .blockers(
              GuardKind.sessionWrite,
              GuardScope.internal(item: capture.path),
            )
            .single
            .purpose,
        'Exporting Evening loop',
      );

      // The page closed and opened again: a fresh cubit sees the hold.
      final later = await withRecording(capture);
      expect(later.state.deleteBlockedBy, 'Exporting Evening loop');

      hold.complete();
      await exporting;
      expect(guards.active, isEmpty);
      expect(cubit.state.deleteBlockedBy, isNull);
      await later.select(later.state.items.single);
      expect(later.state.deleteBlockedBy, isNull);
    });

    test('the DAW package and the DAW project wait for a running render; '
        'the recording itself may go', () async {
      when(() => performance.rendering).thenReturn(true);
      final cubit = await withRecording(take('Evening loop'));

      await cubit.export(LibraryAudioExportKind.dawPackage, purpose: 'p');
      expect(failureOf(cubit), LibraryAudioError.stillRendering);
      expect(drive.copies, isEmpty);

      await cubit.writeProject();
      expect(cubit.state.error, LibraryAudioError.stillRendering);
      expect(dawWrites, isEmpty);

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      expect(drive.files, ['Segno/Performances/Evening loop.wav']);
    });

    test('a session export that fails while building its files leaves no '
        'scratch behind', () async {
      String? scratch;
      when(() => sessions.exportStems('s-a', any())).thenAnswer((call) async {
        scratch = call.positionalArguments[1] as String;
        File('$scratch/track0_lane0_L0.wav').writeAsBytesSync([1]);
        throw const FileSystemException('disk full');
      });
      final cubit = await withSession('s-a', 'Gig');

      await cubit.export(LibraryAudioExportKind.stems, purpose: 'p');

      expect(failureOf(cubit), LibraryAudioError.exportFailed);
      expect(Directory(scratch!).existsSync(), isFalse);
    });

    test('Replace of a two-part take over an earlier three-part export '
        'leaves no part of the earlier one', () async {
      for (var i = 1; i <= 3; i++) {
        File('${drive.mount}/Segno/Performances/Evening loop · Part 00$i.wav')
          ..createSync(recursive: true)
          ..writeAsBytesSync([9]);
      }
      final cubit = await withRecording(take('Evening loop', parts: 2));

      await cubit.export(LibraryAudioExportKind.recording, purpose: 'p');
      await cubit.resolveConflict(ConflictPolicy.replace);

      expect(drive.files, [
        'Segno/Performances/Evening loop · Part 001.wav',
        'Segno/Performances/Evening loop · Part 002.wav',
      ]);
    });

    test('Preview reads Stop while it decodes, a second press withdraws the '
        'start, and its clock counts at the engine rate', () async {
      final landed = Completer<AuditionStart>();
      bool Function()? wanted;
      when(
        () => performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer((call) {
        wanted = call.namedArguments[#stillWanted] as bool Function()?;
        return landed.future;
      });
      final cubit = await withRecording(take('Evening loop'));

      final previewing = cubit.preview();
      expect(cubit.state.preview?.starting, isTrue);
      await cubit.preview();
      expect(cubit.state.preview, isNull);
      expect(wanted!(), isFalse);
      verifyNever(() => sessions.stopAudition());
      landed.complete(
        const AuditionStart(result: EngineResult.invalid, cancelled: true),
      );
      await previewing;
      expect(cubit.state.previewRefusal, isNull);

      when(
        () => performance.startAudition(
          any(),
          stillWanted: any(named: 'stillWanted'),
        ),
      ).thenAnswer(
        (_) async => const AuditionStart(
          result: EngineResult.ok,
          frames: 4800,
          rate: 48000,
          sourceRate: 44100,
        ),
      );
      await cubit.preview();
      expect(cubit.state.preview?.sampleRate, 48000);
    });

    test(
      'a start never seen playing is withdrawn when the cubit gives up',
      () async {
        when(
          () => performance.startAudition(
            any(),
            stillWanted: any(named: 'stillWanted'),
          ),
        ).thenAnswer(
          (_) async => const AuditionStart(
            result: EngineResult.ok,
            frames: 4800,
            rate: 48000,
          ),
        );
        final cubit = await withRecording(take('Evening loop'));

        await cubit.preview();
        await untilPreviewEnds(cubit);

        expect(cubit.state.preview, isNull);
        verify(() => sessions.stopAudition()).called(1);
      },
    );
  });

  group('showRecording (SEG-142)', () {
    late String onDrive;

    setUp(() {
      onDrive = '${temp.path}/usb/Segno/Performances/take';
      when(performance.exportsRoot).thenAnswer((_) async => exports);
      when(() => performance.readManifest(any())).thenReturn(null);
    });

    void takeIsOnDrive() => when(() => performance.readManifest(onDrive))
        .thenReturn(
          const PerformanceManifest(slug: 'take', finalized: true, native: {}),
        );

    test('names the drive that holds the take, through a reload', () async {
      takeIsOnDrive();
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.showRecording(onDrive);
      expect(cubit.state.unlisted, const LibraryRecordingOnDrive('USB'));
      await cubit.load();
      expect(cubit.state.unlisted, const LibraryRecordingOnDrive('USB'));

      when(() => performance.readManifest(onDrive)).thenReturn(null);
      await cubit.load();
      expect(cubit.state.unlisted, const LibraryRecordingGone());
    });

    test('does not name another drive that has a take of that name', () async {
      takeIsOnDrive();
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.showRecording('/media/other/Segno/Performances/take');
      expect(cubit.state.unlisted, const LibraryRecordingOnDrive(null));
    });

    test('a take on an ejected drive still plugged in is not gone', () async {
      drive.status = RemovableVolumeStatus.ejected;
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.showRecording(onDrive);
      expect(cubit.state.unlisted, const LibraryRecordingOnDrive(null));
    });

    test('the newest request wins over a save that loads late', () async {
      final wanted = take('Evening loop');
      const file = '/saved/loop.wav';
      final late = Completer<List<SavedAudio>>();
      when(performance.listSavedAudio).thenAnswer((_) => late.future);
      final cubit = build();
      addTearDown(cubit.close);
      final saving = cubit.showSaved(file);
      await pumpEventQueue();

      when(performance.listSavedAudio).thenAnswer((_) async => []);
      when(performance.listCaptures).thenAnswer((_) async => [wanted]);
      await cubit.showRecording(wanted.path);
      expect(cubit.state.selectedKey, wanted.path);

      late.complete([]);
      await saving;
      expect(cubit.state.folder, LibraryAudioFolder.performances);
      expect(cubit.state.selectedKey, wanted.path);
    });

    test('a folder opened while the list loads ends the request', () async {
      final captures = Completer<List<CaptureSummary>>();
      when(performance.listCaptures).thenAnswer((_) => captures.future);
      final cubit = build();
      addTearDown(cubit.close);
      final showing = cubit.showRecording('$exports/gone');
      await pumpEventQueue();
      cubit.openFolder(LibraryAudioFolder.saved);
      captures.complete([]);
      await showing;
      expect(cubit.state.folder, LibraryAudioFolder.saved);
      expect(cubit.state.unlisted, isNull);
    });

    test('a selection ends the request', () async {
      final other = take('Evening loop');
      when(performance.listCaptures).thenAnswer((_) async => [other]);
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.showRecording('$exports/gone');
      expect(cubit.state.unlisted, const LibraryRecordingGone());
      await cubit.select(cubit.state.recordings.single);
      await cubit.load();
      expect(cubit.state.unlisted, isNull);
      expect(cubit.state.selectedKey, other.path);
    });

    test('Try again after a list that did not read shows the take', () async {
      final wanted = take('Evening loop');
      when(performance.listCaptures).thenThrow(const FileSystemException());
      final cubit = build();
      addTearDown(cubit.close);
      await cubit.showRecording(wanted.path);
      expect(cubit.state.loadFailed, isTrue);
      expect(cubit.state.unlisted, isNull);

      when(performance.listCaptures).thenAnswer((_) async => [wanted]);
      await cubit.load();
      expect(cubit.state.selectedKey, wanted.path);

      // Shown once: a later read does not bring it back.
      cubit.openFolder(LibraryAudioFolder.saved);
      await cubit.load();
      expect(cubit.state.selectedKey, isNull);
    });
  });
}
