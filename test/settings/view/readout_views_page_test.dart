import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/settings/view/readout_views_page.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import 'destination_harness.dart';

void main() {
  late DestinationHarness harness;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
  });

  Future<void> openReadoutViews(WidgetTester tester) async {
    await harness.pump(tester);
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('displays_readout_views')));
    await tester.pumpAndSettle();
  }

  group(ReadoutViewsPage, () {
    testWidgets('Displays opens it, and Back closes it', (tester) async {
      await openReadoutViews(tester);
      expect(find.byType(ReadoutViewsPage), findsOneWidget);
      expect(find.text('Readout views'), findsWidgets);

      await tester.tap(find.byKey(const Key('readout_views_back')));
      await tester.pumpAndSettle();
      expect(find.byType(ReadoutViewsPage), findsNothing);
    });

    testWidgets('the knob reaches and marks everything', (tester) async {
      await openReadoutViews(tester);
      expectKnobReachesEveryTap(tester);
    });

    testWidgets('Escape closes it', (tester) async {
      await openReadoutViews(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ReadoutViewsPage), findsNothing);
    });

    testWidgets('lists every view; the selected track is always on and the '
        'only one it starts on at first', (tester) async {
      await openReadoutViews(tester);
      expect(find.text('Always on'), findsOneWidget);
      for (final view in ['tracks', 'time', 'song']) {
        expect(find.byKey(Key('readout_views_switch_$view')), findsOneWidget);
      }
      expect(
        find.byKey(const Key('readout_views_start_selectedTrack')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('readout_views_start_time')), findsNothing);
    });

    testWidgets('a switch turns a view on and saves it, and the view can '
        'then be started on', (tester) async {
      await openReadoutViews(tester);
      await tester.tap(find.byKey(const Key('readout_views_switch_time')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('readout_views_start_time')));
      await tester.pumpAndSettle();

      final saved = await harness.settings.loadReadoutViews();
      expect(saved.shown, [
        ReadoutViewChoice.selectedTrack,
        ReadoutViewChoice.time,
      ]);
      expect(saved.startsOn, ReadoutViewChoice.time);
      expect(harness.readoutViews.state, saved);
    });

    testWidgets('Follow the foot mode turns on and is saved', (tester) async {
      await openReadoutViews(tester);
      expect(find.text('Follow the foot mode'), findsOneWidget);
      await tester.tap(find.byKey(const Key('readout_views_follow')));
      await tester.pumpAndSettle();
      expect((await harness.settings.loadReadoutViews()).follow, isTrue);
      await tester.tap(find.byKey(const Key('readout_views_follow')));
      await tester.pumpAndSettle();
      expect((await harness.settings.loadReadoutViews()).follow, isFalse);
    });

    testWidgets('turning off the view it starts on starts it on the '
        'selected track', (tester) async {
      await openReadoutViews(tester);
      await tester.tap(find.byKey(const Key('readout_views_switch_song')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('readout_views_start_song')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('readout_views_switch_song')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('readout_views_start_song')), findsNothing);
      expect(
        harness.readoutViews.state.startsOn,
        ReadoutViewChoice.selectedTrack,
      );
    });

    testWidgets('dragging a grip reorders the views', (tester) async {
      await openReadoutViews(tester);
      final grips = find.byType(ReorderableDragStartListener);
      final song = tester.getCenter(grips.at(3));
      final first = tester.getCenter(grips.at(0));
      final gesture = await tester.startGesture(song);
      await tester.pump();
      final travel = first - song - const Offset(0, 30);
      for (var i = 1; i <= 10; i++) {
        await gesture.moveBy(travel / 10);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(harness.readoutViews.state.order.first, ReadoutViewChoice.song);
    });
  });
}
