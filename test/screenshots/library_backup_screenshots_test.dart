@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../helpers/helpers.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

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
    when(session.save).thenAnswer((_) async {});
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
  });

  tearDown(() async {
    WidgetsApp.debugAllowBannerOverride = true;
    await sessionStates.close();
    await drive.close();
    temp.deleteSync(recursive: true);
  });

  Future<void> openLibrary(WidgetTester tester) async {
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
          RepositoryProvider<StorageRepository>.value(value: drive),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<TracksCubit>.value(value: tracks),
          ],
          child: const LibraryPage(),
        ),
      ),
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

  testWidgets('The Backups page (LibBackups)', (tester) async {
    await openLibrary(tester);
    await openBackups(tester);
    await tester.tap(find.byKey(const Key('library_backup_$_id')));
    await tester.pumpAndSettle();
    await shot('usb_list');
  }, skip: !rendersScreenshots);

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

  testWidgets('Retry an interrupted copy', (tester) async {
    drive
      ..failOnCopy = 2
      ..failure = const StorageFailure.volumeLost(3);
    await openLibrary(tester);
    await backUp(tester);
    await shot('interrupted');
  }, skip: !rendersScreenshots);
}
