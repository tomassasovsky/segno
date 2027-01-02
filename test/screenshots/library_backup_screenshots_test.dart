@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/tracks_commands.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/session/application/session_settings_coordinator.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/helpers.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionSettings extends Mock implements SessionSettingsCoordinator;

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockPedalRepository extends Mock implements PedalRepository;

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

const _id = 's-cur';

final _current = SessionSummary(
  id: _id,
  name: 'Evening loop',
  modifiedAt: DateTime(2026, 9, 7, 10),
  trackCount: 3,
  populatedChannels: const [0, 1, 2],
  fxCount: 15,
);

/// Images of the backups (pen section 34, #1178 Part 8; the redesign's
/// LibBackups board, SEG-235) for review. CI renders them into
/// the `screenshots` artifact; nothing compares pixels.
void main() {
  late Directory temp;
  late FakeDrive drive;
  late SessionCubit session;
  late StreamController<SessionState> sessionStates;
  late SessionRepository sessions;
  late PedalRepository pedal;
  late NoticesCubit notices;
  FxPresetsCubit? presets;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(() {
    WidgetsApp.debugAllowBannerOverride = false;
    temp = Directory.systemTemp.createTempSync('segno_backup_view');
    final bundle = '${temp.path}/sessions/$_id';
    for (final f in ['track0_lane0_L0.wav', 'session.json']) {
      File('$bundle/$f')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1]);
    }
    Directory('${temp.path}/usb').createSync();
    drive = FakeDrive('${temp.path}/usb', storageIo: FakeStorageIo());
    sessionStates = StreamController<SessionState>.broadcast();
    session = _MockSessionCubit();
    whenListen(
      session,
      sessionStates.stream,
      initialState: SessionState(
        currentSessionId: _id,
        currentSessionName: 'Evening loop',
        sessions: [_current],
      ),
    );
    when(session.refreshSessions).thenAnswer((_) async {});
    when(session.saveKeepingAudio).thenAnswer((_) async {});
    sessions = _MockSessionRepository();
    when(() => sessions.readPreview(any())).thenAnswer(
      (call) async => SessionPreview(
        summary: call.positionalArguments.first == _id
            ? _current
            : const SessionSummary(id: 's-new', name: 'Evening loop (2)'),
        tracks: const [],
        fxCount: 15,
        sampleRate: 48000,
      ),
    );
    when(() => sessions.bundlePathOf(_id)).thenAnswer((_) async => bundle);
    when(() => sessions.bundleFiles(_id))
        .thenAnswer((_) async => ['track0_lane0_L0.wav', 'session.json']);
    when(() => sessions.listBackups(any())).thenReturn([
      _current,
      const SessionSummary(id: 's-other', name: 'Acoustic set'),
    ]);
    when(() => sessions.stopAudition()).thenReturn(EngineResult.ok);
    pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
    // My sounds: twelve saved on the console, three on the drive, one of
    // them a name already saved.
    presets = null;
    for (final name in ['Warm pad', 'Bright', 'Hall']) {
      File('${drive.mount}/Segno/Sounds/$name.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(_sound(name).toJson()));
    }
  });

  tearDown(() async {
    WidgetsApp.debugAllowBannerOverride = true;
    await sessionStates.close();
    await presets?.close();
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  Future<void> openLibrary(
    WidgetTester tester, {
    Locale? locale,
    StorageCubit? storageCubit,
    StorageRepository? storage,
  }) async {
    notices = NoticesCubit();
    addTearDown(notices.close);
    final looper = _MockLooperBloc();
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: const LooperState(),
    );
    final tracks = _MockTracksCubit();
    when(
      () => tracks.state,
    ).thenReturn(TracksState(names: List.generate(8, (c) => 'TRACK ${c + 1}')));
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<PedalRepository>.value(value: pedal),
          RepositoryProvider<GuardRegistry>.value(value: GuardRegistry()),
          RepositoryProvider<BackingRepository>(
            create: (_) => testBackingRepository(),
          ),
          RepositoryProvider<StorageRepository>.value(value: storage ?? drive),
          RepositoryProvider<SessionSettingsCoordinator>.value(
            value: _MockSessionSettings(),
          ),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<StorageCubit>.value(
              value: storageCubit ?? mockStorageCubit(),
            ),
            BlocProvider<NoticesCubit>.value(value: notices),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider<FxPresetsCubit>.value(value: presets ??= _presets()),
          ],
          child: const LibraryPage(),
        ),
      ),
      notices: notices,
      locale: locale,
    );
    await tester.pumpAndSettle();
  }

  Future<void> more(WidgetTester tester, String option) async {
    await tester.tap(find.byKey(const Key('library_more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('fx_option_$option')));
  }

  Future<void> backUp(WidgetTester tester) async {
    await more(tester, 'backUp');
    await tester.pumpAndSettle();
  }

  Future<void> openBackups(WidgetTester tester) async {
    await more(tester, 'backups');
    await tester.pumpAndSettle();
  }

  Future<void> shot(String name) => expectLater(
    find.byType(Navigator).first,
    matchesGoldenFile('goldens/library_backup_$name.png'),
  );

  testWidgets('Inline copy progress', (tester) async {
    final hold = Completer<void>();
    drive.hold = hold;
    await openLibrary(tester);
    await more(tester, 'backUp');
    // The sheet closes; the copy holds.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await shot('progress');
    hold.complete();
    await tester.pumpAndSettle();
  }, skip: !rendersScreenshots);

  // The result with Eject, then the drive out or still in (SEG-179).
  for (final (name, status, failed, locale) in [
    ('done', RemovableVolumeStatus.mounted, false, null),
    ('done_safe', RemovableVolumeStatus.ejected, false, null),
    ('done_eject_failed', RemovableVolumeStatus.mounted, true, null),
    ('done_es', RemovableVolumeStatus.mounted, false, const Locale('es')),
  ]) {
    testWidgets('Backed up, with Eject: $name', (tester) async {
      final states = StreamController<StorageState>.broadcast();
      addTearDown(states.close);
      await openLibrary(
        tester,
        locale: locale,
        storageCubit: mockStorageCubit(
          state: StorageState(volumes: [drive.volume]),
          states: states.stream,
        ),
      );
      await backUp(tester);
      drive.status = status;
      states.add(
        StorageState(
          volumes: [drive.volume],
          ejectFailed: failed ? drive.generation : null,
        ),
      );
      await tester.pumpAndSettle();
      await shot(name);
    }, skip: !rendersScreenshots);
  }

  testWidgets('Backed up, with the changes saved apart', (tester) async {
    const apart = (session: 'Evening loop', changes: 'New session 5');
    when(session.saveKeepingAudio).thenAnswer((_) async {
      sessionStates.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.savedAs,
          currentSessionId: 's-new',
          currentSessionName: 'New session 5',
          savedApart: apart,
          sessions: [
            SessionSummary(
              id: 's-new',
              name: 'New session 5',
              modifiedAt: DateTime(2026, 9, 7, 11),
            ),
            _current,
          ],
        ),
      );
    });
    await openLibrary(tester);
    await more(tester, 'backUp');
    await tester.pump(const Duration(milliseconds: 500));
    notices.show(
      sessionKeptApartNotice(
        const SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.savedAs,
          savedApart: apart,
        ),
      )!,
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await shot('kept_apart');
    await tester.pump(const Duration(seconds: 30));
  }, skip: !rendersScreenshots);

  testWidgets('The Backups page (LibBackups)', (tester) async {
    // Made in the test's own zone, so its writes run on the test's clock.
    final saved = presets = _presets();
    for (final name in _saved) {
      await saved.save(name: name, entries: _sound(name).entries);
    }
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_$_id')));
    await tester.pumpAndSettle();
    await shot('usb_list');
  }, skip: !rendersScreenshots);

  testWidgets('The Backups page with two drives in', (tester) async {
    Directory('${temp.path}/usb2').createSync();
    final other = FakeDrive(
      '${temp.path}/usb2',
      storageIo: FakeStorageIo(),
      generation: 4,
      label: 'STUDIO',
    );
    addTearDown(other.close);
    final both = FakeDrives([drive, other]);
    await openLibrary(tester, storage: both);
    both.announce();
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backups_drive_4')));
    await tester.pumpAndSettle();
    await shot('usb_two_drives');
  }, skip: !rendersScreenshots);

  testWidgets('A restore that runs', (tester) async {
    final hold = Completer<String>();
    when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_$_id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_restore')));
    // Into the bar's sweep: it shows no share.
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await shot('restoring');
    hold.complete('s-new');
    await tester.pumpAndSettle();
  }, skip: !rendersScreenshots);

  testWidgets('A restore that failed after the page closed', (tester) async {
    final hold = Completer<String>();
    when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_$_id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_restore')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('library_backups_back')));
    await tester.pump(const Duration(seconds: 1));
    hold.completeError(const FileSystemException('disk full'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await shot('restore_failed_away');
    await tester.pumpAndSettle(const Duration(seconds: 1));
  }, skip: !rendersScreenshots);

  // The board's case: one of the drive's three is already saved, so Keep
  // mine adds the other two. Spanish for its longer line.
  for (final (locale, name) in const [
    (Locale('en'), 'sounds_clash'),
    (Locale('es'), 'sounds_clash_es'),
  ]) {
    testWidgets('My sounds: a name already there asks first, $locale', (
      tester,
    ) async {
      // Made in the test's own zone, so its writes run on the test's clock.
      final saved = presets = _presets();
      for (final name in _saved) {
        await saved.save(name: name, entries: _sound(name).entries);
      }
      await openLibrary(tester, locale: locale);
      await openBackups(tester);
      await tester.tap(find.byKey(const Key('library_sounds_add')));
      await tester.pumpAndSettle();
      await shot(name);
    }, skip: !rendersScreenshots);
  }

  testWidgets('Matching backup name', (tester) async {
    File('${drive.mount}/Segno/Sessions/$_id/session.json')
      ..createSync(recursive: true)
      ..writeAsBytesSync([9]);
    await openLibrary(tester);
    await backUp(tester);
    await shot('conflict');
  }, skip: !rendersScreenshots);

  testWidgets('Restored session selected', (tester) async {
    when(() => sessions.restoreFrom(any())).thenAnswer((_) async => 's-new');
    when(session.refreshSessions).thenAnswer((_) async {
      sessionStates.add(
        SessionState(
          currentSessionId: _id,
          currentSessionName: 'Evening loop',
          sessions: [
            _current,
            SessionSummary(
              id: 's-new',
              name: 'Evening loop (2)',
              modifiedAt: DateTime(2026, 9, 7, 10),
              trackCount: 3,
              populatedChannels: const [0, 1, 2],
            ),
          ],
        ),
      );
    });
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_$_id')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_restore')));
    await tester.pumpAndSettle();
    await shot('restored');
  }, skip: !rendersScreenshots);

  // A session whose recordings are missing or damaged (SEG-58): what to
  // find, the copies of one, all found, and none found.
  for (final locale in const [Locale('en'), Locale('es')]) {
    testWidgets('Missing audio, $locale', (tester) async {
      registerFallbackValue(repairRecordings.first);
      var copies = const <AudioCopy>[
        internalCopy,
        AudioCopy(
          path: '/usb/Segno/Sessions/s-cur/audio/a.wav',
          sessionName: 'Evening loop',
          onDrive: true,
        ),
      ];
      when(
        () => sessions.findCopies(
          any(),
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async => copies);
      await openLibrary(tester, locale: locale);
      Future<void> fail(List<AudioToRepair> recordings, int count) async {
        sessionStates.add(
          SessionState(
            status: SessionStatus.failure,
            failureCount: count,
            error: SessionError.audioDamaged,
            audioToRepair: recordings,
            failedSessionId: _id,
            sessions: [_current],
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> tap(String key) async {
        await tester.tap(find.byKey(Key('session_repair_$key')));
        await tester.pumpAndSettle();
      }

      final code = locale.languageCode;
      await fail([...repairRecordings, unverifiedRecording], 1);
      await shot('missing_audio_$code');
      await tap('find_0');
      await shot('missing_audio_copies_$code');
      await tap('back');
      await tap('cancel');
      await shot('missing_audio_cancelled_$code');
      await fail(repairRecordings, 2);
      await tap('find_0');
      await tap('use_0');
      await tap('find_1');
      await tap('use_0');
      await shot('missing_audio_ready_$code');
      await tap('cancel');

      // One recording has a copy, chosen, and the other has none.
      when(() => sessions.withoutAudio(any(), any())).thenAnswer(
        (_) async => const SessionWithoutAudio(empty: [], less: [1]),
      );
      when(
        () => sessions.findCopies(
          repairRecordings.last,
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async => const []);
      await fail(repairRecordings, 3);
      await shot('missing_audio_one_found_$code');
      await tap('find_0');
      await tap('use_0');
      await shot('missing_audio_without_one_$code');
      await tap('cancel');

      // The longest line: most tracks lose something, and one recording was
      // saved before copies could be checked.
      copies = const [];
      when(() => sessions.withoutAudio(any(), any())).thenAnswer(
        (_) async =>
            const SessionWithoutAudio(empty: [1, 2, 3, 4], less: [5, 6, 7]),
      );
      await fail([...repairRecordings, unverifiedRecording], 4);
      await shot('missing_audio_without_$code');
      await tap('cancel');

      when(() => sessions.withoutAudio(any(), any()))
          .thenAnswer((_) async => null);
      await fail(repairRecordings, 5);
      await shot('missing_audio_nothing_left_$code');
      await tap('cancel');

      final searching = Completer<List<AudioCopy>>();
      when(
        () => sessions.findCopies(
          any(),
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) => searching.future);
      await fail(repairRecordings, 6);
      await shot('missing_audio_searching_$code');
      await tap('find_1');
      searching.complete(const []);
      await tester.pumpAndSettle();
      await shot('missing_audio_none_$code');
    }, skip: !rendersScreenshots);
  }

  testWidgets('Retry an interrupted copy', (tester) async {
    drive
      ..failOnCopy = 2
      ..failure = const StorageFailure.volumeLost(3);
    await openLibrary(tester);
    await backUp(tester);
    await shot('interrupted');
  }, skip: !rendersScreenshots);
}

/// The console's twelve saved sounds in the shots.
const _saved = [
  'Warm pad',
  'Clean verse',
  'Crunch',
  'Space',
  'Slapback',
  'Shimmer',
  'Lo-fi',
  'Tremble',
  'Octave up',
  'Wah',
  'Room',
  'Dub',
];

/// A saved sound called [name]: one delay.
FxUserPreset _sound(String name) => FxUserPreset(
  id: 'p-$name',
  name: name,
  entries: [BuiltInEffect(type: TrackEffectType.delay)],
  isRack: false,
);

/// An empty saved list.
FxPresetsCubit _presets() =>
    FxPresetsCubit(settings: SettingsRepository(store: FakeKeyValueStore()));
