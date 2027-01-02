import 'dart:async';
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
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/tracks_commands.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockTracksCubit extends MockCubit<TracksState> implements TracksCubit;

class _MockLooperRepository extends Mock implements LooperRepository;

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

/// Pen section 34's six tiles against a fake drive (#1178 Part 8).
void main() {
  late AppLocalizations l10n;
  late Directory temp;
  late FakeDrive drive;
  late SessionCubit session;
  late StreamController<SessionState> sessionStates;
  late SessionRepository sessions;
  late PedalRepository pedal;
  late LooperRepository looperRepository;
  late NoticesCubit notices;

  setUpAll(() async {
    l10n = await AppLocalizations.delegate.load(const Locale('en'));
  });

  setUp(() {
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
    looperRepository = _MockLooperRepository();
    when(() => looperRepository.holdsBounce).thenReturn(false);
    pedal = _MockPedalRepository();
    when(() => pedal.events).thenAnswer((_) => const Stream.empty());
  });

  tearDown(() async {
    await sessionStates.close();
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  Future<void> openLibrary(
    WidgetTester tester, {
    StorageRepository? volumes,
    StorageCubit? storageCubit,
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
          RepositoryProvider<LooperRepository>.value(value: looperRepository),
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
            BlocProvider<StorageCubit>.value(
              value: storageCubit ?? mockStorageCubit(),
            ),
            BlocProvider<NoticesCubit>.value(value: notices),
            BlocProvider<TracksCubit>.value(value: tracks),
            BlocProvider(
              create: (_) => FxPresetsCubit(
                settings: SettingsRepository(store: FakeKeyValueStore()),
              ),
            ),
          ],
          // The stage under the Library says a session action's outcome.
          child: const BlocListener<SessionCubit, SessionState>(
            listener: showSessionOutcome,
            child: LibraryPage(),
          ),
        ),
      ),
      notices: notices,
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

  testWidgets('Back up to USB from More saves the open session first, and a '
      'finished backup says so (SEG-177)', (tester) async {
    await openLibrary(tester);
    expect(find.byKey(const Key('library_return_to_tracks')), findsOneWidget);

    await backUp(tester);

    verify(session.saveKeepingAudio).called(1);
    verifyNever(session.save);
    expect(drive.files, [
      'Segno/Sessions/$_id/session.json',
      'Segno/Sessions/$_id/track0_lane0_L0.wav',
    ]);
    expect(drive.leasePurposes, [WritePurpose.backup]);
    expect(find.text(l10n.libraryBackedUp), findsOneWidget);
  });

  testWidgets('with two drives it asks which one, and backs up there', (
    tester,
  ) async {
    Directory('${temp.path}/usb2').createSync();
    final other = FakeDrive(
      '${temp.path}/usb2',
      storageIo: FakeStorageIo(),
      generation: 4,
    );
    addTearDown(other.close);
    await openLibrary(
      tester,
      volumes: FakeDrives([drive, other]),
      storageCubit: mockStorageCubit(
        state: StorageState(volumes: [drive.volume, other.volume]),
      ),
    );
    await backUp(tester);
    expect(find.text(l10n.libraryDriveTitle), findsOneWidget);

    await tester.tap(find.byKey(const Key('library_drive_4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_drive_continue')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library_backed_up')), findsOneWidget);
    expect(other.files, hasLength(2));
    expect(drive.files, isEmpty);
  });

  testWidgets('Eject on the result: Ejecting with Cancel, then Safe to remove '
      'once the drive is out, and a failed eject says so', (tester) async {
    final states = StreamController<StorageState>.broadcast();
    addTearDown(states.close);
    final storage = mockStorageCubit(
      state: StorageState(volumes: [drive.volume]),
      states: states.stream,
    );
    await openLibrary(tester, storageCubit: storage);
    await backUp(tester);
    verify(() => storage.forgetEjectFailure(drive.generation)).called(1);
    expect(find.text(l10n.libraryBackedUp), findsOneWidget);

    final eject = find.byKey(const Key('library_eject'));
    await tester.tap(eject);
    await tester.pumpAndSettle();
    verify(() => storage.eject(drive.generation)).called(1);
    // The tap alone does not say it is safe.
    expect(find.text(l10n.storageUsbSafeToRemove), findsNothing);

    states.add(
      StorageState(volumes: [drive.volume], ejectFailed: drive.generation),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageEjectFailed), findsOneWidget);
    expect(find.text(l10n.storageUsbSafeToRemove), findsNothing);
    expect(
      find.descendant(of: eject, matching: find.text(l10n.storageEject)),
      findsOneWidget,
    );

    drive.status = RemovableVolumeStatus.ejecting;
    states.add(StorageState(volumes: [drive.volume]));
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageUsbEjecting), findsOneWidget);
    expect(find.text(l10n.storageUsbSafeToRemove), findsNothing);
    await tester.tap(eject);
    await tester.pumpAndSettle();
    verify(storage.cancelEject).called(1);

    drive.status = RemovableVolumeStatus.ejected;
    states.add(StorageState(volumes: [drive.volume]));
    await tester.pumpAndSettle();
    expect(find.text(l10n.storageUsbSafeToRemove), findsOneWidget);
    expect(eject, findsNothing);
  });

  testWidgets('Eject waits while something else is written to the '
      'drive', (tester) async {
    final storage = mockStorageCubit(
      state: StorageState(
        volumes: [drive.volume],
        holders: {
          drive.generation: const {WritePurpose.recording},
        },
      ),
    );
    await openLibrary(tester, storageCubit: storage);
    await backUp(tester);
    await tester.tap(find.byKey(const Key('library_eject')));
    await tester.pumpAndSettle();
    verifyNever(() => storage.eject(any()));
  });

  testWidgets('Back up to USB of a rig that no longer holds the open '
      "session's audio: the drive gets the session asked for, which stays "
      'selected, and the header says where the changes went (SEG-138)', (
    tester,
  ) async {
    when(session.saveKeepingAudio).thenAnswer((_) async {
      sessionStates.add(
        SessionState(
          status: SessionStatus.success,
          outcome: SessionOutcome.savedAs,
          currentSessionId: 's-new',
          currentSessionName: 'New session 5',
          savedApart: (session: 'Evening loop', changes: 'New session 5'),
          sessions: [
            const SessionSummary(id: 's-new', name: 'New session 5'),
            _current,
          ],
        ),
      );
    });
    await openLibrary(tester);
    await more(tester, 'backUp');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(drive.files, [
      'Segno/Sessions/$_id/session.json',
      'Segno/Sessions/$_id/track0_lane0_L0.wav',
    ]);
    // Done, said on the session that was asked for.
    expect(find.text(l10n.libraryBackedUp), findsOneWidget);
    // `Saved as` goes by first, then where the changes went.
    final kept = find.textContaining(
      l10n.sessionKeptApart('Evening loop', 'New session 5'),
      findRichText: true,
    );
    for (var i = 0; i < 100 && kept.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(kept, findsOneWidget);
    // On two lines, not cut before the new session's name, its last words.
    expect(
      find.ancestor(
        of: kept,
        matching: find.byKey(const Key('notice_sentence_wrapped')),
        matchRoot: true,
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
  });

  testWidgets('A save that fails backs nothing up', (tester) async {
    when(session.saveKeepingAudio).thenAnswer((_) async {
      sessionStates.add(
        SessionState(
          status: SessionStatus.failure,
          failureCount: 1,
          error: SessionError.unknown,
          currentSessionId: _id,
          currentSessionName: 'Evening loop',
          sessions: [_current],
        ),
      );
      await Future<void>.delayed(Duration.zero);
    });
    await openLibrary(tester);
    await backUp(tester);

    expect(drive.files, isEmpty);
    expect(find.text(l10n.libraryBackedUp), findsNothing);
  });

  testWidgets('Inline copy progress: Backing up with Cancel, which leaves '
      'nothing', (tester) async {
    final hold = Completer<void>();
    drive.hold = hold;
    await openLibrary(tester);
    await more(tester, 'backUp');
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(
      find.text(l10n.libraryBackingUpSaved('Evening loop')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('library_backup_bar')), findsOneWidget);
    expect(find.byKey(const Key('library_return_to_tracks')), findsNothing);

    await tester.tap(find.byKey(const Key('library_backup_cancel')));
    hold.complete();
    await tester.pumpAndSettle();

    expect(drive.files, isEmpty);
    expect(find.byKey(const Key('library_return_to_tracks')), findsOneWidget);
  });

  testWidgets('Matching backup name: Cancel, Keep both and Replace', (
    tester,
  ) async {
    File('${drive.mount}/Segno/Sessions/$_id/session.json')
      ..createSync(recursive: true)
      ..writeAsBytesSync([9]);
    await openLibrary(tester);
    await backUp(tester);

    expect(find.text(l10n.libraryBackupConflictTitle), findsOneWidget);
    expect(find.text(l10n.libraryAudioKeepBoth), findsOneWidget);
    expect(find.text(l10n.libraryBackupReplace), findsOneWidget);
    expect(drive.copies, isEmpty);

    await tester.tap(find.byKey(const Key('library_backup_dialog_cancel')));
    await tester.pumpAndSettle();
    expect(drive.copies, isEmpty);

    await backUp(tester);
    await tester.tap(find.byKey(const Key('library_backup_replace')));
    await tester.pumpAndSettle();

    expect(drive.files, [
      'Segno/Sessions/$_id/session.json',
      'Segno/Sessions/$_id/track0_lane0_L0.wav',
    ]);
    expect(
      File('${drive.mount}/Segno/Sessions/$_id/session.json').readAsBytesSync(),
      [1],
    );
  });

  testWidgets('Retry an interrupted copy: the drive went away, nothing '
      'changed, Retry finishes it', (tester) async {
    drive
      ..failOnCopy = 2
      ..failure = const StorageFailure.volumeLost(3);
    await openLibrary(tester);
    await backUp(tester);

    expect(find.text(l10n.libraryBackupInterrupted), findsOneWidget);
    expect(find.text(l10n.libraryBackupDriveLost), findsOneWidget);
    expect(drive.files, isEmpty);

    drive.failOnCopy = null;
    await tester.tap(find.byKey(const Key('library_backup_retry')));
    await tester.pumpAndSettle();

    expect(drive.files, hasLength(2));
    expect(find.text(l10n.libraryBackedUp), findsOneWidget);
  });

  testWidgets('The Backups page: the drive and its backups, Restore to '
      'Library once a backup is selected', (tester) async {
    await openLibrary(tester);
    await openBackups(tester);

    expect(find.text(l10n.libraryBackupsOn('USB', 2)), findsOneWidget);
    expect(find.text('Acoustic set'), findsOneWidget);
    expect(find.text(l10n.libraryRestoreAdds), findsOneWidget);
    expect(
      find.textContaining(
        '${l10n.libraryTrackCount(3)} · ${l10n.libraryBackupFx(15)}',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('library_restore')));
    await tester.pumpAndSettle();
    verifyNever(() => sessions.restoreFrom(any()));
  });

  testWidgets('Restored session selected: the Backups page closes on the '
      'copy, with Load session, and the catalog is read again', (tester) async {
    when(() => sessions.restoreFrom(any())).thenAnswer((_) async => 's-new');
    when(session.refreshSessions).thenAnswer((_) async {
      sessionStates.add(
        SessionState(
          currentSessionId: _id,
          currentSessionName: 'Evening loop',
          sessions: [
            _current,
            const SessionSummary(id: 's-new', name: 'Evening loop (2)'),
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

    verify(() => sessions.restoreFrom('${drive.mount}/Segno/Sessions/$_id'))
        .called(1);
    verify(session.refreshSessions).called(greaterThan(1));
    expect(find.byKey(const Key('library_backups')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('library_preview')),
        matching: find.text('Evening loop (2)'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('library_open_session')), findsOneWidget);
  });

  testWidgets('a restore that fails says so and adds nothing', (tester) async {
    when(() => sessions.restoreFrom(any()))
        .thenThrow(const FileSystemException('gone'));
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_s-other')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('library_restore')));
    await tester.pumpAndSettle();

    expect(find.text(l10n.libraryRestoreFailed), findsOneWidget);
    expect(find.byKey(const Key('library_backups')), findsOneWidget);
  });

  /// Starts a restore of `Acoustic set` that waits for [hold].
  Future<void> startRestore(WidgetTester tester, Completer<String> hold) async {
    when(() => sessions.restoreFrom(any())).thenAnswer((_) => hold.future);
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_s-other')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library_restore')));
    await tester.pump();
  }

  testWidgets('while a restore runs, Restoring and the bar stand in place of '
      'the button; the page then closes', (tester) async {
    final hold = Completer<String>();
    await startRestore(tester, hold);

    expect(find.text(l10n.libraryRestoring('Acoustic set')), findsOneWidget);
    expect(find.byKey(const Key('library_restore_bar')), findsOneWidget);
    expect(find.byKey(const Key('library_restore')), findsNothing);
    expect(find.byKey(const Key('library_restore_line')), findsNothing);

    hold.complete('s-new');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library_backups_page')), findsNothing);
    expect(find.byKey(const Key('library_page')), findsOneWidget);
  });

  testWidgets('a restore that lands under a question leaves both open', (
    tester,
  ) async {
    final hold = Completer<String>();
    await startRestore(tester, hold);
    final page = tester.element(find.byKey(const Key('library_backups_page')));
    showDialog<void>(
      context: page,
      useRootNavigator: false,
      builder: (_) => const Text('question'),
    );
    await tester.pump(const Duration(seconds: 1));

    hold.complete('s-new');
    await tester.pumpAndSettle();
    expect(find.text('question'), findsOneWidget);
    expect(
      find.byKey(const Key('library_backups_page'), skipOffstage: false),
      findsOneWidget,
    );
    verify(session.refreshSessions).called(greaterThan(1));
  });

  testWidgets('a restore that lands while the page is closing closes nothing '
      'else', (tester) async {
    final hold = Completer<String>();
    await startRestore(tester, hold);
    await tester.tap(find.byKey(const Key('library_backups_back')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byKey(const Key('library_backups_page')), findsOneWidget);

    hold.complete('s-new');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('library_backups_page')), findsNothing);
    expect(find.byKey(const Key('library_page')), findsOneWidget);
  });

  testWidgets('a drive pulled during a restore says so on the page', (
    tester,
  ) async {
    final hold = Completer<String>();
    await startRestore(tester, hold);
    hold.completeError(const FileSystemException('gone'));
    await tester.pumpAndSettle();
    drive
      ..present = false
      ..announce();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('library_connect_usb')), findsOneWidget);
    expect(find.text(l10n.libraryRestoreFailed), findsOneWidget);
  });

  testWidgets('a restore that fails after the page closed says so in the '
      'band', (tester) async {
    final hold = Completer<String>();
    await startRestore(tester, hold);
    await tester.tap(find.byKey(const Key('library_backups_back')));
    await tester.pump(const Duration(seconds: 1));

    hold.completeError(const FileSystemException('disk full'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(l10n.libraryRestoreFailed), findsOneWidget);
    // The message goes by itself.
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });
}
