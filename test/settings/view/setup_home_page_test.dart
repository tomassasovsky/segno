import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/settings.dart';
import 'package:settings_repository/settings_repository.dart';

import 'destination_harness.dart';

void main() {
  late DestinationHarness harness;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
  });

  Future<void> pumpHome(WidgetTester tester) async {
    await harness.pump(tester);
    unawaited(openSegnoSettings());
    await tester.pumpAndSettle();
  }

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(SetupHomePage)));

  Finder tile(SetupDestination destination) =>
      find.byKey(Key('setup_tile_${destination.key}'));

  group('SetupHomePage', () {
    testWidgets('draws the ten tiles in two rows of five, board order', (
      tester,
    ) async {
      await pumpHome(tester);
      expect(find.byType(SetupTile), findsNWidgets(10));
      for (final destination in SetupDestination.values) {
        final rect = tester.getRect(tile(destination));
        final row = destination.index ~/ 5;
        final column = destination.index % 5;
        // The board: 24 px inset under the 112 px band, 16 px gaps, 452 high.
        expect(rect.top, 112 + 24 + row * (452 + 16));
        expect(rect.height, 452);
        expect(rect.left, closeTo(24 + column * (361.6 + 16), 0.01));
      }
    });

    testWidgets('names each tile and the band says the loops keep playing', (
      tester,
    ) async {
      await pumpHome(tester);
      final strings = l10n(tester);
      expect(find.text(strings.setupTitle), findsOneWidget);
      expect(find.text(strings.setupHint), findsOneWidget);
      for (final destination in SetupDestination.values) {
        expect(
          find.descendant(
            of: tile(destination),
            matching: find.text(destination.label(strings)),
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('each tile line says what it is set to now', (tester) async {
      await pumpHome(tester);
      final strings = l10n(tester);
      expect(
        find.text(
          strings.setupLoopSummary(
            strings.looperModeMultiLabel,
            strings.setupStartsOnBar,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text(strings.setupNotConnected), findsOneWidget);
      expect(find.text(strings.setupSoundsSaved(0)), findsOneWidget);
      final level = harness.brightness.state.levelOf(DisplayRole.main);
      expect(
        find.text(strings.setupBrightnessSummary((level * 100).round())),
        findsOneWidget,
      );
    });

    testWidgets('a tile opens its page and back returns to the home', (
      tester,
    ) async {
      await pumpHome(tester);
      await tester.tap(tile(SetupDestination.displays));
      await tester.pumpAndSettle();
      expect(find.byType(DisplaysSettingsPage), findsOneWidget);

      await tester.tap(find.byKey(const Key('loop_settings_back')));
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);
    });

    testWidgets('Appearance leads nowhere until its page lands', (
      tester,
    ) async {
      await pumpHome(tester);
      await tester.tap(tile(SetupDestination.appearance));
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);
      expect(SetupDestination.appearance.open, isNull);
    });

    testWidgets('the cross and Escape close Setup', (tester) async {
      await pumpHome(tester);
      await tester.tap(find.byKey(const Key('setup_leading')));
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsNothing);

      unawaited(openSegnoSettings());
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsNothing);
    });

    testWidgets('the encoder starts on Loop and walks the tiles in order', (
      tester,
    ) async {
      await pumpHome(tester);
      bool focused(SetupDestination destination) => Focus.of(
        tester.element(
          find
              .descendant(of: tile(destination), matching: find.byType(Text))
              .first,
        ),
      ).hasFocus;
      expect(focused(SetupDestination.loop), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focused(SetupDestination.pedals), isTrue);
    });

    testWidgets('Power shows only on the console', (tester) async {
      await harness.pump(tester);
      segnoNavigatorKey.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => const SetupHomePage(powerAvailable: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('setup_power')), findsOneWidget);

      segnoNavigatorKey.currentState!.pop();
      unawaited(openSegnoSettings());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('setup_power')), findsNothing);
    });
  });
}
