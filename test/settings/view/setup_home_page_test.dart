import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/settings/view/setup_tile_art.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:update_repository/update_repository.dart';
import 'package:wifi_client/wifi_client.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';
import 'destination_harness.dart';

void main() {
  // The Appearance page is laid out for the console's own fonts.
  setUpAll(loadBundledFonts);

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

    testWidgets('the knob reaches and marks everything', (tester) async {
      await pumpHome(tester);
      expectKnobReachesEveryTap(tester);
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
      expect(
        find.descendant(
          of: tile(SetupDestination.pedals),
          matching: find.text(strings.setupNotConnected),
        ),
        findsOneWidget,
      );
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

      await tester.tap(
        find.descendant(
          of: find.byType(DisplaysSettingsPage),
          matching: find.byKey(const Key('setup_leading')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsOneWidget);
    });

    testWidgets('Appearance opens its page', (tester) async {
      await pumpHome(tester);
      await tester.tap(tile(SetupDestination.appearance));
      await tester.pumpAndSettle();
      expect(find.byType(AppearancePage), findsOneWidget);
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

    testWidgets('a press of the encoder opens the tile it is on', (
      tester,
    ) async {
      await pumpHome(tester);
      // Back from Loop to the first tile.
      FocusManager.instance.primaryFocus!.previousFocus();
      await tester.pump();
      Actions.maybeInvoke(
        FocusManager.instance.primaryFocus!.context!,
        const ActivateIntent(),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SetupHomePage), findsNothing);
      expect(find.byType(AppearancePage), findsOneWidget);
    });

    testWidgets('the band has no Power; the hint ends at the right edge', (
      tester,
    ) async {
      await pumpHome(tester);
      expect(find.byKey(const Key('setup_power')), findsNothing);
      expect(
        tester.getRect(find.text(l10n(tester).setupHint)).right,
        closeTo(1920 - 24, 1),
      );
    });

    testWidgets('every tile has a line, even with nothing known yet', (
      tester,
    ) async {
      await pumpHome(tester);
      final strings = l10n(tester);
      String line(SetupDestination destination) => tester
          .widgetList<Text>(
            find.descendant(of: tile(destination), matching: find.byType(Text)),
          )
          .last
          .data!;
      expect(
        line(SetupDestination.appearance),
        strings.appearanceTrackViewMeters,
      );
      expect(line(SetupDestination.io), strings.setupInputsInUse(0));
      expect(line(SetupDestination.midi), strings.setupNoTempo);
      expect(line(SetupDestination.network), strings.setupNotConnected);
      expect(line(SetupDestination.updates), strings.setupNotAvailable);
      for (final destination in SetupDestination.values) {
        expect(line(destination), isNotEmpty, reason: destination.name);
      }
    });

    testWidgets('the Network line says Checking until the radio is '
        'read', (tester) async {
      final reading = harness.wifi.pending = Completer<WifiStatus>();
      await pumpHome(tester);
      final strings = l10n(tester);
      final network = tile(SetupDestination.network);
      Finder says(String text) =>
          find.descendant(of: network, matching: find.text(text));
      expect(says(strings.setupChecking), findsOneWidget);
      expect(says(strings.setupNotConnected), findsNothing);

      reading.completeError(
        const WifiHelperException('segno-wifi-ctl: unreadable status'),
      );
      await tester.pumpAndSettle();
      expect(says(strings.setupNotAvailable), findsOneWidget);
    });

    testWidgets('the Network line is read again when its page '
        'closes', (tester) async {
      await pumpHome(tester);
      final strings = l10n(tester);
      Finder says(String text) => find.descendant(
        of: tile(SetupDestination.network),
        matching: find.text(text),
      );
      expect(says(strings.setupNotConnected), findsOneWidget);
      await tester.tap(tile(SetupDestination.network));
      await tester.pumpAndSettle();
      harness.wifi.reply = const WifiStatus(
        supported: true,
        enabled: true,
        connected: true,
        ssid: 'Rehearsal',
      );
      expect(find.byType(NetworkSettingsPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('setup_leading')).last);
      await tester.pumpAndSettle();
      expect(says('Rehearsal'), findsOneWidget);
    });

    for (final (name, ssid, wired, text) in [
      (
        'names the wired link while Wi-Fi is not connected',
        '',
        const WiredStatus(connected: true, ip: '192.168.1.50'),
        'Wired',
      ),
      (
        'names the Wi-Fi network while both are up',
        'Rehearsal',
        const WiredStatus(connected: true, ip: '192.168.1.50'),
        'Rehearsal',
      ),
      (
        'says Not connected with a cable that gives no connection',
        '',
        const WiredStatus(connected: false),
        'Not connected',
      ),
    ]) {
      testWidgets('the Network line $name', (tester) async {
        harness.wifi.reply = WifiStatus(
          supported: true,
          enabled: true,
          connected: ssid.isNotEmpty,
          ssid: ssid,
          wired: wired,
        );
        await pumpHome(tester);
        expect(
          find.descendant(
            of: tile(SetupDestination.network),
            matching: find.text(text),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('the lines and pictures read the console', (tester) async {
      harness.wifi.reply = const WifiStatus(
        supported: true,
        enabled: true,
        connected: true,
        ssid: 'Home Wi-Fi',
      );
      await harness.pump(
        tester,
        looperState: const LooperState(
          transport: TransportState(
            tempoBpm: 84,
            tempoSource: TempoSource.external,
          ),
          status: EngineStatus(
            isConnected: true,
            devicePresent: true,
            inputChannels: 2,
          ),
          tracks: [
            // Input 0 twice, and one past the interface: one input in use.
            Track(lanes: [Lane(inputChannel: 0)]),
            Track(
              channel: 1,
              lanes: [Lane(inputChannel: 0), Lane(inputChannel: 5)],
            ),
          ],
        ),
        sessionState: const SessionState(
          sessions: [
            SessionSummary(id: 'a', name: 'A'),
            SessionSummary(id: 'b', name: 'B'),
          ],
        ),
        updateState: UpdateState(
          supported: true,
          phase: UpdatePhase.downloading,
          progress: 0.42,
          currentVersion: Version.parse('2.4.0'),
        ),
      );
      unawaited(openSegnoSettings());
      await tester.pumpAndSettle();
      final strings = l10n(tester);
      expect(find.text(strings.setupInputsInUse(1)), findsOneWidget);
      expect(find.text(strings.setupTempoFromClock), findsOneWidget);
      expect(find.text('Home Wi-Fi'), findsOneWidget);
      expect(find.text(strings.setupUpdateDownloading(42)), findsOneWidget);
      List<String> art(SetupDestination destination) => tester
          .widget<SetupTileArt>(
            find.descendant(
              of: tile(destination),
              matching: find.byType(SetupTileArt),
            ),
          )
          .lines;
      expect(art(SetupDestination.midi), [strings.setupBpmIn('84')]);
      expect(
        art(SetupDestination.storage).first,
        strings.setupSessionsCount(2),
      );
      expect(art(SetupDestination.updates), [strings.setupVersion('2.4.0')]);
    });

    testWidgets('the art sits centred over the name, as the board has it', (
      tester,
    ) async {
      await pumpHome(tester);
      final art = tester.getRect(
        find.descendant(
          of: tile(SetupDestination.loop),
          matching: find.byType(SetupTileArt),
        ),
      );
      // The board: the Loop picture's box starts at x 452.4.
      expect(art.left, closeTo(452.4, 0.5));
      expect(art.width, closeTo(260, 0.01));
    });
  });

  group('Setup opens as (Appearance)', () {
    final sheet = find.byKey(const Key('setup_sheet'));
    // The band's leading button at its full size, as it is in either.
    const leadingSize = Size(64, 64);

    testWidgets('Full screen: Setup and its pages cover the screen', (
      tester,
    ) async {
      await pumpHome(tester);
      expect(sheet, findsNothing);
      expect(
        tester.getRect(find.byType(SetupHomePage)),
        const Rect.fromLTWH(0, 0, 1920, 1080),
      );
      expect(
        tester.getSize(find.byKey(const Key('setup_leading'))),
        leadingSize,
      );
      await tester.tap(tile(SetupDestination.displays));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.byType(SetupHomePage), findsNothing);
    });

    testWidgets('Sheet: Setup rises in a sheet over the stage, its pages '
        'open in the same place, and the cross closes it', (tester) async {
      setupSheetEnabled = true;
      harness = DestinationHarness(setupOpensAs: SetupOpensAs.sheet);
      await pumpHome(tester);
      expect(sheet, findsOneWidget);
      final rect = tester.getRect(sheet);
      // Where the SetupAltSheet board draws the sheet: 440 down, 24 in.
      expect(rect, const Rect.fromLTRB(24, 440, 1896, 1080));
      // The page lays out at full size under the grabber, never scaled
      // (owner, 2026-12-21).
      final home = tester.getRect(find.byType(SetupHomePage));
      expect(home, const Rect.fromLTRB(24, 480, 1896, 1080));
      expect(
        tester.getSize(find.byKey(const Key('setup_leading')).last),
        leadingSize,
      );

      // The second row of tiles is under the sheet's edge: the body scrolls
      // to it.
      await tester.ensureVisible(tile(SetupDestination.displays));
      await tester.pumpAndSettle();
      await tester.tap(tile(SetupDestination.displays));
      await tester.pumpAndSettle();
      expect(find.byType(DisplaysSettingsPage), findsOneWidget);
      // The page's sheet sits where the home's does.
      expect(tester.getRect(sheet.last), rect);

      await tester.tap(find.byKey(const Key('setup_leading')).last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('setup_leading')).last);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(find.byType(SetupHomePage), findsNothing);
    });

    testWidgets('a stored sheet opens the full page while the sheet is off', (
      tester,
    ) async {
      harness = DestinationHarness(setupOpensAs: SetupOpensAs.sheet);
      await pumpHome(tester);
      expect(sheet, findsNothing);
      expect(
        tester.getRect(find.byType(SetupHomePage)),
        const Rect.fromLTWH(0, 0, 1920, 1080),
      );
    });

    testWidgets('the Appearance tile says how Setup opens', (tester) async {
      setupSheetEnabled = true;
      harness = DestinationHarness(setupOpensAs: SetupOpensAs.sheet);
      await pumpHome(tester);
      final strings = l10n(tester);
      expect(
        find.text(
          strings.setupAppearanceSummaryOf(
            strings.appearanceTrackViewMeters,
            strings.setupAppearanceOpensSheet,
          ),
        ),
        findsOneWidget,
      );
    });
  });
}
