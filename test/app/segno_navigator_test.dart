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
  tearDown(resetSegnoNavigatorForTest);

  late _Flaky repository;
  late NoticesCubit notices;
  late StageEditCubit edits;

  Future<void> pump(WidgetTester tester) async {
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
          navigatorObservers: [segnoRouteStack],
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

    /// Opens a page over the stage, holding a draft when [changed].
    Future<void> openPage(WidgetTester tester, {required bool changed}) async {
      segnoNavigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => LeaveGuard(
            changed: changed,
            onSave: () {},
            child: const Text('page'),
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
      unawaited(openFx(destination: const FxDestination.recordedTrack(2)));
      await tester.pumpAndSettle();
      expect(find.text('page'), findsOneWidget);
      expect(message(), isNull);

      segnoNavigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(message()?.id, AppNoticeId.fxCatalogue);
      notices.clear(AppNoticeId.fxCatalogue);
    });

    testWidgets('a page opened while the effects load stays', (tester) async {
      await pump(tester);
      final read = repository.held = Completer<void>();
      unawaited(openSound());
      await openPage(tester, changed: true);

      read.complete();
      await tester.pumpAndSettle();
      expect(find.text('page'), findsOneWidget);
      expect(find.byKey(const Key('leave_sheet')), findsNothing);
    });

    testWidgets('effects that load ask before a page with changes closes', (
      tester,
    ) async {
      await pump(tester);
      repository.broken = false;
      const track = FxDestination.recordedTrack(2);
      await openPage(tester, changed: true);

      unawaited(openFx(destination: track));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('leave_sheet')), findsOneWidget);
      expect(edits.state.open, isFalse);

      await tester.tap(find.byKey(const Key('leave_cancel')));
      await tester.pumpAndSettle();
      expect(find.text('page'), findsOneWidget);
      expect(edits.state.open, isFalse);

      await openPage(tester, changed: false);
      unawaited(openFx(destination: track));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('leave_discard')));
      await tester.pumpAndSettle();
      expect(find.text('stage'), findsOneWidget);
    });

    testWidgets('Try again opens the effects asked for once they load', (
      tester,
    ) async {
      await pump(tester);
      const track = FxDestination.recordedTrack(2);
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
