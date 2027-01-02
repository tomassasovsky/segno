@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/backing/application/backing_player.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/library/cubit/library_backing_cubit.dart';
import 'package:segno/library/cubit/library_loop_cubit.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/helpers.dart';
import '../helpers/mock_backing_player.dart';
import '../helpers/mock_tracks_cubit.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockLooper extends Mock implements LooperRepository;

class _MockPerformance extends Mock implements PerformanceRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

/// The boards' evening.
final _now = DateTime(2026, 12, 21, 23, 30);

/// The heights of `LibAudio`'s 93 bars, out of 240.
const _bars = <double>[
  47.5,
  43.4,
  65.8,
  92.6,
  110.5,
  110.7,
  93.8,
  70.9,
  58.4,
  69,
  104.7,
  154.6,
  199.6,
  221.1,
  210.2,
  171.9,
  122,
  57.7,
  57.4,
  56.9,
  68.4,
  77.5,
  73.5,
  55.2,
  55.8,
  74.5,
  78.8,
  69.7,
  57.6,
  57,
  78,
  119.8,
  169.8,
  209.2,
  114.5,
  201.5,
  157.2,
  107.1,
  70.2,
  58.2,
  69.5,
  91.8,
  108.9,
  109.3,
  91.9,
  65.5,
  43.9,
  54.6,
  53.7,
  50.8,
  58.5,
  59.9,
  127.5,
  173.3,
  204.4,
  207.4,
  180.4,
  134.5,
  89.3,
  63.1,
  64.7,
  89.4,
  121.9,
  144.3,
  145.3,
  124.9,
  93.1,
  63.9,
  44.6,
  45.1,
  47.5,
  58.6,
  85.2,
  124.3,
  163,
  185.6,
  181.3,
  151.3,
  108.9,
  73.4,
  61.3,
  78,
  115,
  154.6,
  178.3,
  96.1,
  148.6,
  109.8,
  74.6,
  53.2,
  45.5,
  43.6,
  52.9,
];

/// Images of Library > Audio to compare with the boards LibAudio,
/// LibAudioCopy, LibAudioCopying and LibAudioCopied.
/// CI renders them into the `screenshots` artifact; nothing compares pixels.
const _manifest = PerformanceManifest(slug: 'x', finalized: true, native: {});

void main() {
  setUpAll(() async {
    registerFallbackValue(
      const CaptureSummary(
        path: '',
        name: '',
        durationFrames: 0,
        sampleRate: 0,
        parts: [],
      ),
    );
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  late Directory temp;
  late FakeDrive drive;

  setUp(() {
    WidgetsApp.debugAllowBannerOverride = false;
    temp = Directory.systemTemp.createTempSync('segno_audio_shots');
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive(
      '${temp.path}/usb',
      storageIo: FakeStorageIo(),
      label: 'SEGNO USB',
    );
  });

  tearDown(() async {
    WidgetsApp.debugAllowBannerOverride = true;
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  CaptureSummary take(
    String name, {
    required int seconds,
    required DateTime at,
    int parts = 1,
    bool recovered = false,
  }) {
    final dir = '${temp.path}/exports/$name';
    return CaptureSummary(
      path: dir,
      name: name,
      startedAt: at,
      durationFrames: 48000 * seconds,
      sampleRate: 48000,
      recovered: recovered,
      parts: [
        for (var i = 1; i <= parts; i++)
          CapturePart(
            stream: 0,
            index: i,
            file: 'master-00$i.wav',
            frames: 48000 * seconds ~/ parts,
            bytes:
                (File('$dir/master-00$i.wav')
                      ..createSync(recursive: true)
                      ..writeAsBytesSync(List.filled(100, i)))
                    .lengthSync(),
          ),
      ],
    );
  }

  Future<void> pump(
    WidgetTester tester, {
    StorageRepository? volumes,
    Locale? locale,
    bool empty = false,
    bool unreadable = false,
    double? rendering,
    StorageCubit? storageCubit,
    BackingPlayer? backing,
    ({String path, PerformanceManifest? manifest})? opensOn,
    double textScale = 1,
  }) async {
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = _MockSessionCubit();
    when(session.refreshSessions).thenAnswer((_) async {});
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: const SessionState(),
    );
    final sessions = _MockSessionRepository();
    when(sessions.listSessions).thenAnswer(
      (_) async => [
        SessionSummary(
          id: 's-1',
          name: 'Evening loop',
          modifiedAt: DateTime(2026, 12, 21, 23, 4),
        ),
        SessionSummary(
          id: 's-2',
          name: 'Ambient set',
          modifiedAt: DateTime(2026, 12, 14, 20),
        ),
      ],
    );
    when(() => sessions.mixdownOf(any())).thenAnswer(
      (_) async => const SessionMixdown(
        frames: 48000 * 202,
        sampleRate: 48000,
        bytes: 1,
      ),
    );
    when(sessions.stopAudition).thenReturn(EngineResult.ok);
    when(sessions.auditionState).thenReturn(const AuditionState());
    when(() => sessions.readMixdownPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer(
          (_) async =>
              Float32List.fromList([for (final bar in _bars) bar / 240]),
        );
    final performance = _MockPerformance();
    when(() => performance.rendering).thenReturn(false);
    when(performance.listSavedAudio).thenAnswer((_) async => const []);
    when(() => performance.renameCapture(any(), any()))
        .thenThrow(const PerformanceNameCollision(slug: 'x'));
    when(performance.listCaptures).thenAnswer(
      (_) async => [
        if (!empty) ...[
          take(
            'Evening loop, take 2',
            seconds: 222,
            at: DateTime(2026, 12, 21, 23, 4),
          ),
          take(
            'Evening loop, take 1',
            seconds: 83,
            at: DateTime(2026, 12, 21, 22, 51),
          ),
          take(
            'Sunday rehearsal, take 1',
            seconds: 3061,
            parts: 3,
            recovered: true,
            at: DateTime(2026, 12, 20, 18),
          ),
          take(
            'Ambient set, take 3',
            seconds: 728,
            at: DateTime(2026, 12, 14, 21),
          ),
          take(
            'Ambient set, take 1',
            seconds: 580,
            at: DateTime(2026, 12, 14, 20),
          ),
          take(
            'Band practice, take 1',
            seconds: 1455,
            at: DateTime(2026, 12, 12, 20),
          ),
        ],
      ],
    );
    if (unreadable) {
      when(performance.listCaptures).thenThrow(const FileSystemException());
    }
    if (rendering != null) {
      when(() => performance.stemsRendered(any())).thenReturn(false);
      when(
        () => performance.renderStems(
          any(),
          cancelled: any(named: 'cancelled'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((call) {
        (call.namedArguments[#onProgress] as void Function(double))(rendering);
        return Completer<bool>().future;
      });
    }
    when(() => performance.readPeaks(any(), buckets: any(named: 'buckets')))
        .thenAnswer(
          (_) async =>
              Float32List.fromList([for (final bar in _bars) bar / 240]),
        );
    when(performance.exportsRoot)
        .thenAnswer((_) async => '${temp.path}/exports');
    when(() => performance.readManifest(any())).thenReturn(opensOn?.manifest);
    final recording = ValueNotifier(opensOn?.path);
    addTearDown(recording.dispose);
    final pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
    final looper = _MockLooperBloc();
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(),
    );
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<PerformanceRepository>.value(value: performance),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<GuardRegistry>.value(value: GuardRegistry()),
          RepositoryProvider<BackingRepository>(
            create: (_) => testBackingRepository(),
          ),
          RepositoryProvider<StorageRepository>.value(value: volumes ?? drive),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider(
              create: (context) => LibraryBackingCubit(
                player: backing ?? mockBackingPlayer(),
                performance: context.read<PerformanceRepository>(),
                sessions: context.read<SessionRepository>(),
                storage: context.read<StorageRepository>(),
                files: context.read<BackingRepository>().store,
                guards: context.read<GuardRegistry>(),
              ),
            ),
            BlocProvider<TracksCubit>.value(value: mockTracksCubit()),
            BlocProvider(
              create: (context) => LibraryLoopCubit(
                looper: _MockLooper(),
                performance: context.read<PerformanceRepository>(),
                sessions: context.read<SessionRepository>(),
                storage: context.read<StorageRepository>(),
                files: context.read<BackingRepository>().store,
                guards: context.read<GuardRegistry>(),
              ),
            ),
            BlocProvider<StorageCubit>.value(
              value: storageCubit ?? mockStorageCubit(),
            ),
          ],
          child: LibraryPage(recording: recording),
        ),
      ),
      locale: locale,
    );
    await tester.pumpAndSettle();
    if (opensOn != null) return;
    await tester.tap(find.byKey(const Key('library_tab_audio')));
    await tester.pumpAndSettle();
  }

  Finder row(String name) =>
      find.byKey(Key('library_audio_row_${temp.path}/exports/$name'));

  Future<void> select(WidgetTester tester, String name) async {
    await tester.tap(row(name));
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  const take1 = 'Evening loop, take 1';

  /// Selects the board's take and opens the copy sheet (or what stands in
  /// its place).
  Future<void> copyTake(WidgetTester tester) async {
    await select(tester, take1);
    await press(tester, 'library_audio_main');
  }

  void shoot(String name, Future<void> Function(WidgetTester tester) body) =>
      testWidgets(name, (tester) async {
        await withClock(Clock.fixed(_now), () => body(tester));
        await expectLater(
          find.byType(Navigator).first,
          matchesGoldenFile('goldens/library_audio_$name.png'),
        );
        if (drive.hold case final hold? when !hold.isCompleted) {
          hold.complete();
          await tester.pumpAndSettle();
        }
      }, skip: !rendersScreenshots);

  void holdAt(int bytes) => drive
    ..hold = Completer<void>()
    ..heldAt = bytes;

  // The four boards.
  shoot('selected', (tester) async {
    await pump(tester);
    await select(tester, take1);
  });

  shoot('copy', (tester) async {
    await pump(tester);
    await copyTake(tester);
  });

  shoot('copying', (tester) async {
    holdAt(64);
    await pump(tester);
    await copyTake(tester);
    await press(tester, 'library_copy_start');
  });

  // Where the copy is, with Eject; then the drive ejecting, out and stuck
  // (SEG-179).
  for (final (name, status, failed, locale) in [
    ('copied', RemovableVolumeStatus.mounted, false, null),
    ('eject_ejecting', RemovableVolumeStatus.ejecting, false, null),
    ('eject_safe', RemovableVolumeStatus.ejected, false, null),
    ('eject_failed', RemovableVolumeStatus.mounted, true, null),
    ('es_copied', RemovableVolumeStatus.mounted, false, const Locale('es')),
    (
      'es_eject_failed',
      RemovableVolumeStatus.mounted,
      true,
      const Locale('es'),
    ),
  ]) {
    shoot(name, (tester) async {
      final states = StreamController<StorageState>.broadcast();
      addTearDown(states.close);
      await pump(
        tester,
        locale: locale,
        storageCubit: mockStorageCubit(
          state: StorageState(volumes: [drive.volume]),
          states: states.stream,
        ),
      );
      await copyTake(tester);
      await press(tester, 'library_copy_start');
      drive.status = status;
      states.add(
        StorageState(
          volumes: [drive.volume],
          ejectFailed: failed ? drive.generation : null,
        ),
      );
      await tester.pumpAndSettle();
    });
  }

  // What the boards do not draw.
  shoot('nothing_selected', pump);

  shoot('recovered_parts', (tester) async {
    await pump(tester);
    await select(tester, 'Sunday rehearsal, take 1');
  });

  shoot('session_exports', (tester) async {
    await pump(tester);
    await press(tester, 'library_audio_folder_sessions');
    await press(tester, 'library_audio_row_session:s-1');
  });

  shoot('other_copying', (tester) async {
    holdAt(64);
    await pump(tester);
    await copyTake(tester);
    await press(tester, 'library_copy_start');
    await select(tester, 'Ambient set, take 3');
  });

  // Which drive (SEG-185): both in, the chosen one pulled, both pulled.
  for (final (name, left, locale) in [
    ('which_drive', 2, null),
    ('which_drive_pulled', 1, null),
    ('which_drive_none', 0, null),
    ('es_which_drive', 2, const Locale('es')),
  ]) {
    shoot(name, (tester) async {
      Directory('${temp.path}/usb2').createSync();
      final other = FakeDrive(
        '${temp.path}/usb2',
        storageIo: FakeStorageIo(),
        generation: 4,
        label: 'STUDIO',
      );
      addTearDown(other.close);
      final states = StreamController<StorageState>.broadcast();
      addTearDown(states.close);
      const space = {
        3: (totalBytes: 32000000000, freeBytes: 24200000000),
        4: (totalBytes: 128000000000, freeBytes: 101500000000),
      };
      await pump(
        tester,
        locale: locale,
        volumes: FakeDrives([drive, other]),
        storageCubit: mockStorageCubit(
          state: StorageState(
            volumes: [drive.volume, other.volume],
            volumeSpace: space,
          ),
          states: states.stream,
        ),
      );
      await copyTake(tester);
      states.add(
        StorageState(
          volumes: [
            other.volume,
            drive.volume,
          ].reversed.skip(2 - left).toList(),
          volumeSpace: space,
        ),
      );
      await tester.pumpAndSettle();
    });
  }

  // Opened from a saved take's notice (SEG-142): the take, and a take the
  // list does not hold.
  for (final (language, locale, textScale) in const [
    ('', null, 1.0),
    ('es_', Locale('es'), 1.0),
    ('large_', null, 1.3),
  ]) {
    shoot('${language}from_notice', (tester) async {
      await pump(
        tester,
        locale: locale,
        textScale: textScale,
        opensOn: (path: '${temp.path}/exports/$take1', manifest: null),
      );
    });
    for (final (name, path, manifest) in const [
      ('on_drive', 'usb/Segno/Performances/x', _manifest),
      ('drive_gone', 'gone/Segno/Performances/x', null),
      ('renamed_or_deleted', 'exports/x', null),
    ]) {
      shoot('${language}from_notice_$name', (tester) async {
        await pump(
          tester,
          locale: locale,
          textScale: textScale,
          opensOn: (path: '${temp.path}/$path', manifest: manifest),
        );
      });
    }
  }

  shoot('load_failed', (tester) => pump(tester, unreadable: true));

  shoot('rendering_stems', (tester) async {
    await pump(tester, rendering: 0.38);
    await select(tester, take1);
    await press(tester, 'library_audio_daw_project');
  });

  shoot('empty', (tester) => pump(tester, empty: true));

  shoot('conflict', (tester) async {
    File('${drive.mount}/Segno/Performances/$take1.wav')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    await pump(tester);
    await copyTake(tester);
    await press(tester, 'library_copy_start');
  });

  shoot('connect', (tester) async {
    await pump(tester, volumes: NoDrive());
    await copyTake(tester);
  });

  shoot('full', (tester) async {
    drive.spaceAnswer = const (totalBytes: 1, freeBytes: 0);
    await pump(tester);
    await copyTake(tester);
    await press(tester, 'library_copy_start');
  });

  // Use as backing (SEG-60): adding, loaded, the question while another file
  // plays, and why not.
  for (final (name, player, locale)
      in <(String, BackingPlayer Function(), Locale?)>[
        (
          'backing_adding',
          () =>
              mockBackingPlayer(import: () => Completer<BackingAsset>().future),
          null,
        ),
        ('backing_loaded', mockBackingPlayer, null),
        (
          'backing_replace',
          () => mockBackingPlayer(
            state: const BackingState(
              loaded: BackingItem(digest: 'x', name: 'Rain, 90 bpm.wav'),
              player: BackingPlayerState(transport: BackingTransport.playing),
            ),
          ),
          null,
        ),
        (
          'backing_not_loaded',
          () => mockBackingPlayer(outcome: UseAsBackingOutcome.refused),
          null,
        ),
        ('es_backing_loaded', mockBackingPlayer, const Locale('es')),
      ]) {
    shoot(name, (tester) async {
      await pump(tester, backing: player(), locale: locale);
      await select(tester, take1);
      await press(tester, 'library_audio_use_as_backing');
    });
  }

  shoot('backing_too_long', (tester) async {
    await pump(tester);
    await select(tester, 'Band practice, take 1');
    await press(tester, 'library_audio_use_as_backing');
  });

  shoot('rename', (tester) async {
    await pump(tester);
    await select(tester, take1);
    await press(tester, 'library_audio_rename');
  });

  shoot('rename_taken', (tester) async {
    await pump(tester);
    await select(tester, take1);
    await press(tester, 'library_audio_rename');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
  });

  shoot('delete', (tester) async {
    await pump(tester);
    await select(tester, take1);
    await press(tester, 'library_audio_delete');
  });

  shoot('es_selected', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await select(tester, 'Sunday rehearsal, take 1');
  });

  shoot('es_copy', (tester) async {
    await pump(tester, locale: const Locale('es'));
    await copyTake(tester);
    await press(tester, 'library_copy_dawPackage');
  });

  shoot('es_copying', (tester) async {
    holdAt(64);
    await pump(tester, locale: const Locale('es'));
    await copyTake(tester);
    await press(tester, 'library_copy_start');
  });

  // The largest file a FAT32 drive cannot hold (#1794).
  shoot('es_too_large', (tester) async {
    await drive.close();
    drive = FakeDrive(
      '${temp.path}/usb',
      storageIo: FakeStorageIo(),
      fsType: 'vfat',
      label: 'SEGNO USB',
    );
    await pump(tester, locale: const Locale('es'));
    // Sparse: 4 GiB long, nothing written.
    File('${temp.path}/exports/$take1/master-001.wav')
        .openSync(mode: FileMode.write)
      ..truncateSync(1 << 32)
      ..closeSync();
    await copyTake(tester);
    await press(tester, 'library_copy_start');
  });
}
