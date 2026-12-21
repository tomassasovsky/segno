import 'dart:async';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:update_repository/update_repository.dart';

import 'destination_harness.dart';

/// A console whose facts are exactly the ones given.
class _FactsClient extends UnsupportedConsoleFactsClient {
  const new(this._facts);

  final ConsoleFacts _facts;

  @override
  bool get isSupported => true;

  @override
  Future<ConsoleFactsReading> facts() async => (
    name: _facts.name,
    serial: _facts.serial,
    systemImage: _facts.systemImage,
    panels: _facts.panels,
    lastFlashed: _facts.lastFlashed == null
        ? null
        : (
            firmware: _facts.lastFlashed!.firmware,
            protocol: _facts.lastFlashed!.protocol,
          ),
  );
}

void main() {
  late DestinationHarness harness;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
  });

  AppLocalizations l10n(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(Scaffold).first));

  Finder inRow(String key, String text) =>
      find.descendant(of: find.byKey(Key(key)), matching: find.text(text));

  const console = ConsoleFacts(
    serial: '10000000abcd1234',
    systemImage: '1.2.3',
    panels: ['LG ULTRAFINE', 'Segno 7'],
    lastFlashed: ConsoleBoardFlash(firmware: '1.4', protocol: 3),
  );

  Future<void> openAbout(
    WidgetTester tester, {
    ConsoleFacts facts = console,
    FakePedalLink? link,
    AudioSetupState audioState = const AudioSetupState(),
  }) async {
    await harness.pump(
      tester,
      factsClient: _FactsClient(facts),
      pedalLink: link,
      audioState: audioState,
      updateState: UpdateState(currentVersion: Version.parse('1.0.0')),
    );
    unawaited(openAboutSettings());
    await tester.pumpAndSettle();
  }

  Future<void> openFirmware(WidgetTester tester, {FakePedalLink? link}) async {
    await harness.pump(
      tester,
      factsClient: const _FactsClient(console),
      pedalLink: link,
    );
    unawaited(openControllerFirmware());
    await tester.pumpAndSettle();
  }

  group('About', () {
    testWidgets('This console shows every fact the console read', (
      tester,
    ) async {
      await openAbout(
        tester,
        audioState: const AudioSetupState(
          engineStatus: EngineStatus(
            isConnected: true,
            deviceName: 'Scarlett 4i4 4th Gen',
            sampleRate: 48000,
            bufferFrames: 128,
          ),
        ),
      );
      final strings = l10n(tester);

      expect(find.text(strings.aboutTitle), findsOneWidget);
      expect(find.text(strings.aboutThisConsolePanel), findsOneWidget);
      expect(inRow('about_name', strings.aboutDefaultName), findsOneWidget);
      expect(find.byKey(const Key('about_rename')), findsOneWidget);
      expect(
        inRow(
          'about_version',
          strings.aboutVersionValue('1.0.0', strings.setupStable),
        ),
        findsOneWidget,
      );
      expect(inRow('about_image', '1.2.3'), findsOneWidget);
      expect(inRow('about_serial', '10000000abcd1234'), findsOneWidget);
      expect(
        inRow(
          'about_interface',
          strings.aboutInterfaceValue(
            'Scarlett 4i4 4th Gen',
            strings.sampleRateKhzLabel(48000),
          ),
        ),
        findsOneWidget,
      );
      expect(inRow('about_displays', 'LG ULTRAFINE, Segno 7'), findsOneWidget);
      expect(find.text(strings.aboutScreenRow(2)), findsOneWidget);
      expect(inRow('about_licence', strings.aboutLicenceValue), findsOne);
      // The pen's preview line is a mockup's, not the product's.
      expect(find.textContaining('simulated'), findsNothing);
    });

    testWidgets('three blocks of one width and one height, 14 apart, as '
        'SysAbout draws them', (tester) async {
      await openAbout(tester);
      final left = tester.getRect(find.byKey(const Key('about_this_console')));
      final middle = tester.getRect(find.byKey(const Key('about_connected')));
      final right = tester.getRect(find.byKey(const Key('about_licenses')));
      expect(left.left, 24);
      expect(right.right, 1920 - 24);
      expect(middle.left - left.right, 14);
      expect(right.left - middle.right, 14);
      expect(left.width, closeTo(middle.width, 0.01));
      expect(left.height, middle.height);
      expect(left.height, right.height);
    });

    testWidgets('a fact the console did not read has no row', (tester) async {
      await openAbout(tester, facts: const ConsoleFacts(systemImage: '1.2.3'));
      expect(find.byKey(const Key('about_image')), findsOneWidget);
      expect(find.byKey(const Key('about_name')), findsNothing);
      expect(find.byKey(const Key('about_serial')), findsNothing);
      expect(find.byKey(const Key('about_displays')), findsNothing);
      // Nothing is open, so no interface is named.
      expect(find.byKey(const Key('about_interface')), findsNothing);
    });

    testWidgets('Rename opens the rename sheet; a new name shows on the row', (
      tester,
    ) async {
      await openAbout(tester);
      final strings = l10n(tester);
      await tester.tap(find.byKey(const Key('about_rename')));
      await tester.pumpAndSettle();
      expect(find.text(strings.aboutRenameTitle), findsOneWidget);
      expect(find.byKey(const Key('console_rename_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('console_rename_cancel')));
      await tester.pumpAndSettle();

      // The name the sheet hands back goes through the cubit, keyed off the
      // serial the page read.
      await tester
          .element(find.byType(AboutSettingsPage))
          .read<ConsoleFactsCubit>()
          .rename('Stage left');
      await tester.pumpAndSettle();
      expect(inRow('about_name', 'Stage left'), findsOneWidget);
      expect(
        await harness.settings.loadConsoleName('10000000abcd1234'),
        'Stage left',
      );
    });

    testWidgets('a silent board is Not connected', (tester) async {
      await openAbout(tester);
      final strings = l10n(tester);
      expect(
        inRow('about_pedal_board', strings.aboutConnectionDisconnected),
        findsOneWidget,
      );
    });

    testWidgets('a talking board names its firmware', (tester) async {
      final link = FakePedalLink();
      await openAbout(tester, link: link);
      link.hello(firmwareMinor: 6);
      await tester.pumpAndSettle();
      final strings = l10n(tester);
      expect(
        inRow('about_pedal_board', strings.aboutPedalFirmwareValue('1.6')),
        findsOneWidget,
      );
      // Let the hello watchdog lapse so no timer outlives the test.
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets("a talking board's firmware is never the flasher's record", (
      tester,
    ) async {
      await openAbout(tester);
      // A board heard from that named no firmware: ControllerFacts falls
      // back to the flasher's 1.4, which is what the console put there, not
      // what the board runs.
      tester
          .element(find.byType(AboutSettingsPage))
          .read<PedalCubit>()
          .emit(const PedalState(status: PedalLinkStatus.connected));
      await tester.pumpAndSettle();
      final strings = l10n(tester);
      expect(
        inRow('about_pedal_board', strings.aboutPedalFirmwareValue('1.4')),
        findsNothing,
      );
      expect(
        inRow('about_pedal_board', strings.aboutConnectionConnected),
        findsOneWidget,
      );
    });

    testWidgets('Open-source notices counts the registry and opens it', (
      tester,
    ) async {
      LicenseRegistry.addLicense(
        () => Stream.fromIterable([
          const LicenseEntryWithLineBreaks(['about_pkg'], 'ABOUT TERMS'),
        ]),
      );
      await openAbout(tester);
      await tester.tap(find.byKey(const Key('about_notices')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('console_licence_about_pkg')), findsOne);
    });

    testWidgets('the encoder reaches the notices and opens them', (
      tester,
    ) async {
      await openAbout(tester);
      Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(const Key('about_notices')),
            matching: find.byType(GestureDetector),
          ),
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('console_licences_sheet')), findsOneWidget);
    });
  });

  group('Controller firmware', () {
    testWidgets('states the installed facts and that updating is not '
        'supported', (tester) async {
      await openFirmware(tester);
      final strings = l10n(tester);

      expect(find.text(strings.controllerFirmwareTitle), findsOneWidget);
      expect(find.text(strings.controllerFirmwareCrumb), findsOneWidget);
      expect(find.text(strings.controllerInstalledPanel), findsOneWidget);
      expect(inRow('controller_firmware', '1.4'), findsOneWidget);
      expect(
        inRow('controller_firmware', strings.aboutLastFlashedCaption),
        findsOneWidget,
      );
      expect(inRow('controller_protocol', '3'), findsOneWidget);
      expect(find.text(strings.controllerUpdateUnsupported), findsOneWidget);
      expect(find.byKey(const Key('controller_software_updates')), findsOne);
      expect(find.textContaining('simulated'), findsNothing);
    });

    testWidgets('states the USB-C contract, and what would raise it', (
      tester,
    ) async {
      final link = FakePedalLink();
      await openFirmware(tester, link: link);
      final strings = l10n(tester);
      expect(inRow('controller_power', strings.aboutNotReported), findsOne);

      Future<void> report(PedalPowerSupply supply) async {
        link
          ..hello()
          ..emit(PdStatusMessage(supply));
        await tester.pumpAndSettle();
      }

      // The bench unit before its power cycle.
      await report(
        const PedalPowerSupply(
          profile: PedalPowerProfile.matches,
          millivolts: 20000,
          milliamps: 3000,
          maxMilliamps: 4700,
        ),
      );
      expect(inRow('controller_power', '20 V · 3 A · 60 W'), findsOne);
      expect(
        inRow('controller_power', strings.controllerPowerCyclePending('94')),
        findsOne,
      );
      // And after it: nothing to add.
      await report(
        const PedalPowerSupply(
          profile: PedalPowerProfile.matches,
          millivolts: 20000,
          milliamps: 4700,
          maxMilliamps: 4700,
        ),
      );
      expect(inRow('controller_power', '20 V · 4.7 A · 94 W'), findsOne);
      expect(
        inRow('controller_power', strings.controllerPowerCyclePending('94')),
        findsNothing,
      );
      // A 65 W brick.
      await report(
        const PedalPowerSupply(
          profile: PedalPowerProfile.matches,
          millivolts: 20000,
          milliamps: 3250,
          maxMilliamps: 3250,
        ),
      );
      expect(inRow('controller_power', '20 V · 3.25 A · 65 W'), findsOne);
      expect(inRow('controller_power', strings.controllerPowerWeak), findsOne);
      // A trigger that did not answer.
      await report(const PedalPowerSupply(profile: PedalPowerProfile.notRead));
      expect(
        inRow('controller_power', strings.controllerPowerNoContract),
        findsOne,
      );
      expect(
        inRow('controller_power', strings.controllerPowerNotRead),
        findsOne,
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('Software updates goes back down to Updates', (tester) async {
      await harness.pump(tester, factsClient: const _FactsClient(console));
      unawaited(openUpdateSettings());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('updates_controller_row')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('controller_software_updates')));
      await tester.pumpAndSettle();
      expect(find.byType(UpdatesSettingsPage), findsOneWidget);
      expect(find.byType(ControllerFirmwarePage), findsNothing);
    });

    testWidgets('Software updates opens Updates when it is not underneath', (
      tester,
    ) async {
      await harness.pump(tester);
      unawaited(openControllerFirmware());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('controller_software_updates')));
      await tester.pumpAndSettle();
      expect(find.byType(UpdatesSettingsPage), findsOneWidget);
    });
  });
}
