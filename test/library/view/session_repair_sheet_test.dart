import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/library/view/session_repair_sheet.dart';
import 'package:session_repository/session_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:storage_repository/testing.dart';

import '../../helpers/helpers.dart';

class _MockSessionRepository extends Mock implements SessionRepository;

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  bool? repaired;
  late SessionRepository sessions;

  setUpAll(() => registerFallbackValue(repairRecordings.first));

  setUp(() {
    repaired = null;
    sessions = _MockSessionRepository();
    when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenAnswer((_) async => const [internalCopy]);
    when(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    ).thenAnswer((_) async {});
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
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () async => repaired = await showSessionRepair(
              context,
              id: 's-a',
              name: 'Evening loop',
              recordings: recordings,
            ),
            child: const Text('open'),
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

  testWidgets('lists what to find, takes a copy of each, and says the '
      'session can open', (tester) async {
    await openSheet(tester);
    expect(find.text('Evening loop'), findsOneWidget);
    expect(find.text('2 audio files to find'), findsOneWidget);
    expect(find.text('Track 2 · Original, Track 3 · Original'), findsOneWidget);
    expect(find.text('Track 2 · Lane 2 · Layer 3'), findsOneWidget);
    expect(find.text(l10n.sessionRepairMissing), findsOneWidget);
    expect(find.text(l10n.sessionRepairDamaged), findsOneWidget);
    final size = tester.getSize(find.byType(SessionRepairBody));

    await tap(tester, 'session_repair_open');
    verifyNever(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    );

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
    expect(repaired, isTrue);
  });

  testWidgets('Cancel changes nothing', (tester) async {
    await openSheet(tester);
    await tap(tester, 'session_repair_find_0');
    await tap(tester, 'session_repair_use_0');
    await tap(tester, 'session_repair_cancel');
    expect(find.byType(SessionRepairSheet), findsNothing);
    verifyNever(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    );
    expect(repaired, isFalse);
  });

  testWidgets('with no copy it says to connect the drive, and Back returns', (
    tester,
  ) async {
    when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenAnswer((_) async => const []);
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

  testWidgets('a page opened over it while the copies are written stays', (
    tester,
  ) async {
    final written = Completer<void>();
    when(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    ).thenAnswer((_) => written.future);
    await openSheet(tester, recordings: [repairRecordings.first]);
    await tap(tester, 'session_repair_find_0');
    await tap(tester, 'session_repair_use_0');
    await tap(tester, 'session_repair_open');
    Navigator.of(tester.element(find.byType(SessionRepairSheet)))
        .push(MaterialPageRoute<void>(builder: (_) => const Text('settings')));
    await tester.pumpAndSettle();

    written.complete();
    await tester.pumpAndSettle();
    expect(find.text('settings'), findsOneWidget);
    expect(find.byType(SessionRepairSheet, skipOffstage: false), findsNothing);
    expect(repaired, isTrue);
  });

  testWidgets('nothing closes it while the copies are written, and a failure '
      'is said in it', (tester) async {
    final written = Completer<void>();
    when(
      () => sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
    ).thenAnswer((_) => written.future);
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
    expect(repaired, isNull);
  });
}
