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
  SessionCopy? toOpen;
  late SessionRepository sessions;

  setUpAll(() => registerFallbackValue(repairRecordings.first));

  setUp(() {
    toOpen = null;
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
            onPressed: () async => toOpen = await showSessionRepair(
              context,
              id: 's-a',
              name: 'Evening loop',
              recordings: recordings,
              liveSettings: () async => const SessionSettings(),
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
    expect(toOpen?.id, 's-a');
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
    expect(toOpen, isNull);
  });

  testWidgets('a search that ends with no copy while its page shows says to '
      'connect the drive, and Back returns', (tester) async {
    final searched = Completer<List<AudioCopy>>();
    when(
      () => sessions.findCopies(
        any(),
        backups: any(named: 'backups'),
        stopped: any(named: 'stopped'),
      ),
    ).thenAnswer((_) => searched.future);
    await openSheet(tester);
    expect(find.text(l10n.sessionRepairSearching), findsOneWidget);
    await tap(tester, 'session_repair_find_0');
    expect(find.text(l10n.sessionRepairSearching), findsOneWidget);
    searched.complete(const []);
    await tester.pumpAndSettle();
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
    expect(toOpen?.id, 's-a');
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
    expect(toOpen, isNull);
  });

  group('when copies are nowhere', () {
    void findNone({required SessionWithoutAudio? left}) {
      when(
        () => sessions.findCopies(
          any(),
          backups: any(named: 'backups'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async => const []);
      when(() => sessions.withoutAudio(any(), any()))
          .thenAnswer((_) async => left);
      when(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) async => (id: 's-new', conversion: null));
    }

    testWidgets('it says which tracks play less, and opens a new session '
        'without them', (tester) async {
      findNone(
        left: const SessionWithoutAudio(empty: [1, 2], less: [3]),
      );
      await openSheet(tester);
      expect(find.text(l10n.sessionRepairLost), findsNWidgets(2));
      expect(find.text(l10n.sessionRepairFind), findsNothing);
      expect(
        find.text(
          'Tracks 2, 3 will be empty. Track 4 will be incomplete.\n'
          'Opens as a new session. This one stays as it is.',
        ),
        findsOneWidget,
      );
      expect(find.text(l10n.sessionRepairOpenWithout), findsOneWidget);

      await tap(tester, 'session_repair_open');
      expect(find.byType(SessionRepairSheet), findsNothing);
      expect(toOpen?.id, 's-new');
      verifyNever(
        () =>
            sessions.repairAudio(any(), any(), stopped: any(named: 'stopped')),
      );
    });

    testWidgets('a new session made while the sheet is being closed from '
        'outside is deleted', (tester) async {
      findNone(
        left: const SessionWithoutAudio(empty: [1], less: []),
      );
      final made = Completer<SessionCopy>();
      when(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      ).thenAnswer((_) => made.future);
      when(() => sessions.deleteSession(any())).thenAnswer((_) async {});
      await openSheet(tester);
      await tap(tester, 'session_repair_open');
      Navigator.of(tester.element(find.byType(SessionRepairSheet)))
          .popUntil((route) => route.isFirst);
      await tester.pump(const Duration(milliseconds: 20));
      made.complete((id: 's-new', conversion: null));
      await tester.pumpAndSettle();
      expect(find.byType(SessionRepairSheet), findsNothing);
      expect(toOpen, isNull);
      verify(() => sessions.deleteSession('s-new')).called(1);
    });

    testWidgets('a failure leaves what the button does in place', (
      tester,
    ) async {
      findNone(
        left: const SessionWithoutAudio(empty: [1], less: []),
      );
      when(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      ).thenThrow(StateError('disk full'));
      await openSheet(tester);
      await tap(tester, 'session_repair_open');
      expect(
        find.text('${l10n.sessionRepairFailed}\nTrack 2 will be empty.'),
        findsOneWidget,
      );
      expect(toOpen, isNull);
    });

    testWidgets('with only Undo or effects lost it says every track plays', (
      tester,
    ) async {
      findNone(
        left: const SessionWithoutAudio(empty: [], less: []),
      );
      await openSheet(tester);
      expect(find.textContaining(l10n.sessionRepairAllPlay), findsOneWidget);
    });

    testWidgets('with nothing left to play there is no button for it', (
      tester,
    ) async {
      findNone(left: null);
      await openSheet(tester);
      expect(find.text(l10n.sessionRepairOpenWithout), findsNothing);
      await tap(tester, 'session_repair_open');
      expect(find.byType(SessionRepairSheet), findsOneWidget);
      verifyNever(
        () => sessions.copyWithoutAudio(
          any(),
          recordings: any(named: 'recordings'),
          copies: any(named: 'copies'),
          liveSettings: any(named: 'liveSettings'),
          stopped: any(named: 'stopped'),
        ),
      );
    });
  });
}
