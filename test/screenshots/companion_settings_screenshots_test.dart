@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:companion_repository/companion_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

import '../companion/helpers/fake_companion_server.dart';
import '../helpers/screenshot_fonts.dart';
import '../settings/view/destination_harness.dart';

/// Setup › Network › Phones and tablets (SEG-295) at 1920x1080, and its row on
/// Network. Rendered with
///
///   flutter test --tags screenshots --update-goldens \
///     test/screenshots/companion_settings_screenshots_test.dart
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  final devices = [
    pairedDevice('a', name: 'Tablet on the stand'),
    pairedDevice('b', name: "Ana's phone"),
  ];

  Future<void> shoot(
    WidgetTester tester,
    String name, {
    required FakeCompanionServer server,
    Future<void> Function() page = openCompanionSettings,
    SetupOpensAs opensAs = SetupOpensAs.fullScreen,
    bool enabled = true,
    bool largeText = false,
    bool explained = false,
    Locale? locale,
    List<CompanionDevice> devices = const [],
    List<String> connected = const [],
  }) async {
    resetSegnoNavigatorForTest();
    setupSheetEnabled = opensAs == SetupOpensAs.sheet;
    final repository = companionRepository(
      server: server,
      settings: await companionSettings(enabled: enabled, devices: devices),
    )..attach(EmptyCompanionConsole());
    await repository.load();
    await DestinationHarness(
      setupOpensAs: opensAs,
    ).pump(tester, companion: repository, largeText: largeText, locale: locale);
    unawaited(
      segnoNavigatorKey.currentContext!.read<ConsoleFactsCubit>().load(),
    );
    unawaited(page());
    await tester.pumpAndSettle();
    if (explained) {
      await tester.tap(
        find.byKey(const Key('explain_Let phones and tablets connect')),
      );
      await tester.pumpAndSettle();
    }
    connected.forEach(server.connect);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/companion_settings_$name.png'),
    );
    await tester.pumpWidget(const SizedBox());
    await repository.close();
  }

  testWidgets('off', (tester) async {
    await shoot(tester, 'off', server: FakeCompanionServer(), enabled: false);
  }, skip: !rendersScreenshots);

  testWidgets('on', (tester) async {
    await shoot(tester, 'on', server: FakeCompanionServer());
  }, skip: !rendersScreenshots);

  testWidgets('explained', (tester) async {
    await shoot(
      tester,
      'explained',
      server: FakeCompanionServer(),
      explained: true,
    );
  }, skip: !rendersScreenshots);

  testWidgets('devices', (tester) async {
    await shoot(
      tester,
      'devices',
      server: FakeCompanionServer()
        ..addresses = ['192.168.1.20', '192.168.1.34'],
      devices: devices,
      connected: ['a'],
    );
  }, skip: !rendersScreenshots);

  testWidgets('no network', (tester) async {
    await shoot(
      tester,
      'no_network',
      server: FakeCompanionServer()..addresses = [],
    );
  }, skip: !rendersScreenshots);

  testWidgets('large text', (tester) async {
    await shoot(
      tester,
      'large_text',
      server: FakeCompanionServer(),
      devices: devices,
      connected: ['a'],
      largeText: true,
    );
  }, skip: !rendersScreenshots);

  testWidgets('Spanish', (tester) async {
    await shoot(
      tester,
      'es',
      server: FakeCompanionServer(),
      devices: devices,
      connected: ['a'],
      largeText: true,
      locale: const Locale('es'),
    );
  }, skip: !rendersScreenshots);

  testWidgets('sheet', (tester) async {
    await shoot(
      tester,
      'sheet',
      server: FakeCompanionServer(),
      devices: devices,
      opensAs: SetupOpensAs.sheet,
    );
  }, skip: !rendersScreenshots);

  testWidgets('failed', (tester) async {
    await shoot(
      tester,
      'failed',
      server: FakeCompanionServer()..isPortTaken = true,
      devices: devices,
    );
  }, skip: !rendersScreenshots);

  testWidgets('network row', (tester) async {
    await shoot(
      tester,
      'network_row',
      server: FakeCompanionServer(),
      page: openNetworkSettings,
    );
  }, skip: !rendersScreenshots);
}
