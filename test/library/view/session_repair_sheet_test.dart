import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/session_repair_sheet.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';

class _MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

class _MockSessionRepository extends Mock implements SessionRepository;

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  late SessionCubit session;
  late SessionRepository sessions;

  setUpAll(() => registerFallbackValue(repairRecordings.first));

  setUp(() {
    session = _MockSessionCubit();
    when(() => session.open(any())).thenAnswer((_) async {});
    sessions = _MockSessionRepository();
    when(() => sessions.findCopies(any(), backups: any(named: 'backups')))
        .thenAnswer((_) async => const [internalCopy]);
    when(() => sessions.repairAudio(any(), any())).thenAnswer((_) async {});
  });

  Future<void> openSheet(
    WidgetTester tester, {
    List<AudioToRepair> recordings = repairRecordings,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider<SessionRepository>.value(value: sessions),
          RepositoryProvider<StorageRepository>.value(value: NoDrive()),
        ],
        child: BlocProvider<SessionCubit>.value(
          value: session,
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(
                showSessionRepair(
                  context,
                  id: 's-a',
                  name: 'Evening loop',
                  recordings: recordings,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('lists what to find, takes a copy of each, and opens the '
      'session', (tester) async {
    await openSheet(tester);
    expect(find.text('Evening loop'), findsOneWidget);
    expect(find.text('2 audio files to find'), findsOneWidget);
    expect(find.text('Track 2 · Original, Track 3 · Original'), findsOneWidget);
    expect(find.text('Track 2 · Lane 2 · Layer 3'), findsOneWidget);
    expect(find.text(l10n.sessionRepairMissing), findsOneWidget);
    expect(find.text(l10n.sessionRepairDamaged), findsOneWidget);
    final size = tester.getSize(find.byType(SessionRepairBody));

    await tap(tester, 'session_repair_open');
    verifyNever(() => sessions.repairAudio(any(), any()));

    await tap(tester, 'session_repair_find_0');
    expect(find.text('Evening loop (2)'), findsOneWidget);
    expect(find.text('Internal · 0:02'), findsOneWidget);
    expect(tester.getSize(find.byType(SessionRepairBody)), size);
    await tap(tester, 'session_repair_use_0');
    expect(find.text('1 audio file to find'), findsOneWidget);

    await tap(tester, 'session_repair_find_1');
    await tap(tester, 'session_repair_use_0');
    expect(find.text(l10n.sessionRepairReady), findsOneWidget);

    await tap(tester, 'session_repair_open');
    expect(find.byType(SessionRepairSheet), findsNothing);
    verify(() => session.open('s-a')).called(1);
  });

  testWidgets('Cancel changes nothing', (tester) async {
    await openSheet(tester);
    await tap(tester, 'session_repair_find_0');
    await tap(tester, 'session_repair_use_0');
    await tap(tester, 'session_repair_cancel');
    expect(find.byType(SessionRepairSheet), findsNothing);
    verifyNever(() => sessions.repairAudio(any(), any()));
    verifyNever(() => session.open(any()));
  });

  testWidgets('with no copy it says to connect the drive, and Back returns', (
    tester,
  ) async {
    when(() => sessions.findCopies(any(), backups: any(named: 'backups')))
        .thenAnswer((_) async => const []);
    await openSheet(tester);
    await tap(tester, 'session_repair_find_0');
    expect(find.text(l10n.sessionRepairNone), findsOneWidget);
    await tap(tester, 'session_repair_back');
    expect(find.byType(SessionRepairList), findsOneWidget);
  });

  testWidgets('a recording no copy can be checked against has no Find', (
    tester,
  ) async {
    await openSheet(tester, recordings: const [unverifiedRecording]);
    expect(find.text('Track 4 · Layer 2 · with effects'), findsOneWidget);
    expect(find.text(l10n.sessionRepairUnverified), findsOneWidget);
    expect(find.byKey(const Key('session_repair_find_0')), findsNothing);
  });

  testWidgets('nothing closes it while the copies are written, and a failure '
      'is said in it', (tester) async {
    final written = Completer<void>();
    when(() => sessions.repairAudio(any(), any()))
        .thenAnswer((_) => written.future);
    await openSheet(tester, recordings: [repairRecordings.first]);
    await tap(tester, 'session_repair_find_0');
    await tap(tester, 'session_repair_use_0');
    await tap(tester, 'session_repair_open');
    await tester.tapAt(const Offset(20, 1000));
    await tester.pumpAndSettle();
    expect(find.text(l10n.sessionRepairCopying), findsOneWidget);

    written.completeError(StateError('disk full'));
    await tester.pumpAndSettle();
    expect(find.text(l10n.sessionRepairFailed), findsOneWidget);
    expect(find.text(l10n.sessionRepairReady), findsOneWidget);
    verifyNever(() => session.open(any()));
  });
}
