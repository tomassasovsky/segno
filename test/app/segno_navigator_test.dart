import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// A catalogue that cannot be read while [broken], counting how often it was
/// asked.
class _Flaky extends TestFxCatalogue {
  bool broken = true;

  /// Holds the read open until completed, when set.
  Completer<void>? held;
  int asked = 0;

  @override
  Future<FxCatalogue> catalogue() async {
    asked++;
    await held?.future;
    if (broken) throw StateError('no assets');
    return FxCatalogue.empty;
  }
}

void main() {
  const track = FxDestination.recordedTrack(2);
  tearDown(resetSegnoNavigatorForTest);

  late _Flaky repository;
  late NoticesCubit notices;
  late StageEditCubit edits;

  Future<void> pump(WidgetTester tester, {bool observed = true}) async {
    repository = _Flaky();
    final catalogue = FxCatalogueCubit(repository: repository, log: silentLog);
    addTearDown(catalogue.close);
    notices = NoticesCubit();
    addTearDown(notices.close);
    edits = StageEditCubit();
    addTearDown(edits.close);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: catalogue),
          BlocProvider.value(value: notices),
          BlocProvider.value(value: edits),
        ],
        child: MaterialApp(
          navigatorKey: segnoNavigatorKey,
          navigatorObservers: [if (observed) segnoRouteStack],
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.neon,
          home: const Text('stage'),
        ),
      ),
    );
  }

  Notice? message() => notices.state.message?.notice;

  group('effects that cannot be loaded', () {
    testWidgets('openSound says so and frees the route for the next open', (
      tester,
    ) async {
      await pump(tester);

      var opens = 0;
      unawaited(openSound().then((_) => opens++));
      await tester.pumpAndSettle();
      expect(message()?.id, AppNoticeId.fxCatalogue);
      expect(message()?.tone, NoticeTone.warning);

      message()!.action!.onPressed();
      await tester.pumpAndSettle();

      expect(opens, 1);
      expect(repository.asked, 2);
      expect(message()?.id, AppNoticeId.fxCatalogue);
      expect(find.byType(SoundPage), findsNothing);
    });

    /// Opens a page over the stage, holding a draft when [changed]. Its Save
    /// leaves it, unless it [stays].
    Future<void> openPage(
      WidgetTester tester, {
      required bool changed,
      String name = 'page',
      bool stays = false,
    }) async {
      segnoNavigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (context) => LeaveGuard(
            changed: changed,
            onSave: () {
              if (!stays) Navigator.of(context).pop();
            },
            child: Text(name),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a failure closes no page, and the stage says it once the '
        'page is left', (tester) async {
      await pump(tester);
      await openPage(tester, changed: false);

      unawaited(openSound());
      unawaited(openFx(destination: track));
      await tester.pumpAndSettle();
      expect(find.text('page'), findsOneWidget);
      expect(message(), isNull);

      segnoNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(message()?.id, AppNoticeId.fxCatalogue);
      notices.clear(AppNoticeId.fxCatalogue);
    });

    for (final broken in [true, false]) {
      testWidgets('a request the player has moved on from is dropped, '
          '${broken ? 'failed' : 'read'}', (tester) async {
        await pump(tester);
        repository.broken = broken;
        final read = repository.held = Completer<void>();
        await openPage(tester, changed: false);
        unawaited(openSound());
        unawaited(openFx(destination: track));
        await openPage(tester, changed: true, name: 'next');

        read.complete();
        await tester.pumpAndSettle();
        expect(find.text('next'), findsOneWidget);
        expect(find.byKey(const Key('leave_sheet')), findsNothing);
        expect(find.byType(SoundPage), findsNothing);
        segnoNavigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.text('page'), findsOneWidget);
        segnoNavigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(edits.state.open, isFalse);
        expect(message(), isNull);
      });
    }

    testWidgets('a view inside a page the player moved to is left alone', (
      tester,
    ) async {
      await pump(tester);
      repository.broken = false;
      final read = repository.held = Completer<void>();
      unawaited(openFx(destination: track));
      // As MIDI controls does: Back inside the page leaves the view.
      final view = ValueNotifier('channel');
      addTearDown(view.dispose);
      segnoNavigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => PopScope(
            canPop: false,
            onPopInvokedWithResult: (_, _) => view.value = 'editor',
            child: const Text('midi'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      read.complete();
      await tester.pumpAndSettle();
      expect(find.text('midi'), findsOneWidget);
      expect(view.value, 'channel');
      expect(edits.state.open, isFalse);
    });

    testWidgets('routes another navigator left behind close nothing', (
      tester,
    ) async {
      final stale = [
        for (final _ in [0, 1])
          MaterialPageRoute<void>(builder: (_) => const SizedBox()),
      ];
      segnoRouteStack
        ..didPush(stale.first, null)
        ..didPush(stale.last, stale.first);
      addTearDown(() => segnoRouteStack.didRemove(stale.last, stale.first));
      await pump(tester, observed: false);
      repository.broken = false;
      await openPage(tester, changed: false);

      // With a page over the stage, then with the stage itself on top.
      for (final asked in [track, const FxDestination.recordedTrack(3)]) {
        unawaited(openFx(destination: asked));
        await tester.pumpAndSettle();
        expect(find.text('stage'), findsOneWidget);
        expect(edits.state.destination, asked);
      }
    });

    group('a page with changes asks before the effects open', () {
      Future<void> ask(WidgetTester tester, {bool stays = false}) async {
        await pump(tester);
        repository.broken = false;
        await openPage(tester, changed: false, name: 'below');
        await openPage(tester, changed: true, stays: stays);
        unawaited(openFx(destination: track));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('leave_sheet')), findsOneWidget);
        expect(edits.state.open, isFalse);
      }

      Future<void> answer(WidgetTester tester, String key) async {
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
      }

      for (final key in ['leave_save', 'leave_discard']) {
        testWidgets('$key leaves and opens them', (tester) async {
          await ask(tester);
          await answer(tester, key);
          expect(find.text('stage'), findsOneWidget);
          expect(edits.state.destination, track);
        });
      }

      testWidgets('Cancel closes nothing and drops the request', (
        tester,
      ) async {
        await ask(tester);
        await answer(tester, 'leave_cancel');
        expect(find.text('page'), findsOneWidget);
        segnoNavigatorKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.text('below'), findsOneWidget);
        expect(edits.state.open, isFalse);
      });

      testWidgets('a Save that keeps the page drops it once the player goes '
          'elsewhere', (tester) async {
        await ask(tester, stays: true);
        await answer(tester, 'leave_save');
        expect(find.text('page'), findsOneWidget);
        await openPage(tester, changed: false, name: 'next');
        segnoNavigatorKey.currentState!.popUntil((route) => route.isFirst);
        await tester.pumpAndSettle();
        expect(edits.state.open, isFalse);
      });
    });

    testWidgets('Try again opens the effects asked for once they load', (
      tester,
    ) async {
      await pump(tester);
      unawaited(openFx(destination: track, add: true));
      await tester.pumpAndSettle();
      expect(edits.state, const StageEditState());

      repository.broken = false;
      message()!.action!.onPressed();
      await tester.pumpAndSettle();

      expect(edits.state.destination, track);
      expect(edits.state.adding, isTrue);
      expect(message(), isNull);
    });
  });
}
