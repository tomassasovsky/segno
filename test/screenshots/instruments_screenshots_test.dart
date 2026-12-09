@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_art/instrument_art.dart';
import 'package:looper_repository/looper_repository.dart' show MonitorMode;
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/view/instruments_page.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import '../helpers/screenshot_fonts.dart';
import '../instruments/helpers/instruments_harness.dart';
import '../instruments/helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  /// Decodes every sound's picture off the fake clock, so the dialog's
  /// cards are not empty.
  Future<void> precacheArt(WidgetTester tester) async {
    final context = tester.element(find.byType(InstrumentsView));
    await tester.runAsync(() async {
      for (final sound in rig.instruments.sounds) {
        await precacheImage(
          AssetImage(
            instrumentArtAsset(sound.id),
            package: instrumentArtPackage,
          ),
          context,
        );
      }
    });
    await tester.pumpAndSettle();
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/instruments_$name.png'),
    );
    await unmount(tester);
  }

  testWidgets('page (gGTXF)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await shoot(tester, 'page');
  }, skip: !rendersScreenshots);

  testWidgets('add instrument (hSy26)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await precacheArt(tester);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_add'))),
    );
    await shoot(tester, 'add_instrument');
  }, skip: !rendersScreenshots);

  testWidgets('unavailable sound (hRKQL)', (tester) async {
    seedUnavailable(rig);
    await pumpInstruments(tester, rig);
    await shoot(tester, 'unavailable_page');
  }, skip: !rendersScreenshots);

  testWidgets('unavailable sound, choose sound (hRKQL)', (tester) async {
    seedUnavailable(rig);
    await pumpInstruments(tester, rig);
    await precacheArt(tester);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_sound'))),
    );
    await shoot(tester, 'unavailable_choose_sound');
  }, skip: !rendersScreenshots);

  testWidgets('live monitoring off (B5PEqI)', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    final keys = rig.settings.confirmed.instruments.first;
    final monitors = rigMonitors(rig);
    await tester.runAsync(() => monitors.setMode(keys.source, MonitorMode.off));
    await pumpInstruments(tester, rig, monitors: monitors);
    await shoot(tester, 'monitoring_off');
  }, skip: !rendersScreenshots);

  testWidgets('appliance, no computer keys', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig, appliance: true);
    await shoot(tester, 'appliance');
  }, skip: !rendersScreenshots);

  testWidgets('every silent reason, in order', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    final keys = rig.settings.confirmed.instruments.first;
    final monitors = rigMonitors(rig);
    await tester.runAsync(
      () => monitors.setMode(keys.source, MonitorMode.auto),
    );
    await pumpInstruments(tester, rig, monitors: monitors);
    rig.unplugAll();
    rig.engine.noteResult = le.EngineResult.notRunning;
    await act(tester, () async {
      await tester.tap(find.byKey(const Key('instruments_key_60')));
      await rig.tick();
    });
    await shoot(tester, 'silent_reasons');
  }, skip: !rendersScreenshots);
}
