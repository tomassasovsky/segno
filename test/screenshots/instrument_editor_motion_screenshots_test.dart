@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/screenshot_fonts.dart';
import '../instruments/helpers/ableton_presets.dart';
import '../instruments/helpers/instruments_harness.dart';
import '../instruments/helpers/instruments_rig.dart';

/// The instrument editor's motion, as 60 fps frames for the review videos
/// (`goldens/motion/<name>/frame_NNNN.png`).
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

  const tick = Duration(microseconds: 16667);

  /// Shoots [count] frames of [name], one tick apart, from [first].
  /// Taps [key] where the rig's file work runs, without settling, so the
  /// frames after it show the change easing in.
  Future<void> commit(WidgetTester tester, String key) =>
      tester.runAsync(() async {
        await tester.tap(find.byKey(Key(key)));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });

  Future<int> frames(
    WidgetTester tester,
    String name,
    int first,
    int count,
  ) async {
    for (var i = 0; i < count; i++) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/motion/$name/frame_${(first + i).toString().padLeft(4, '0')}.png',
        ),
      );
      await tester.pump(tick);
    }
    return first + count;
  }

  Future<void> seed(WidgetTester tester, String device) => tester.runAsync(
    () async {
      await rig.settings.addAbletonPreset(
        sound: editorSound(device, rig.instruments.parametersOfDevice(device)),
        name: 'Night Garden',
      );
      await rig.tick();
    },
  );

  testWidgets('the editor opens from Edit sound and Done closes it', (
    tester,
  ) async {
    await seed(tester, 'Operator');
    await pumpInstruments(tester, rig);
    var n = await frames(tester, 'editor_open', 0, 12);
    await tester.tap(find.byKey(const Key('instruments_edit_sound')));
    n = await frames(tester, 'editor_open', n, 30);
    await tester.tap(find.byKey(const Key('editor_done')));
    n = await frames(tester, 'editor_open', n, 24);
    await tester.pumpAndSettle();
    await unmount(tester);
  }, skip: !rendersScreenshots);

  testWidgets('More settings changes as one button', (tester) async {
    await seed(tester, 'StringStudio');
    await pumpInstruments(tester, rig);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_edit_sound'))),
    );
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('editor_tab_exciter'))),
    );
    var n = await frames(tester, 'more_settings', 0, 6);
    await tester.tap(find.byKey(const Key('editor_more')));
    n = await frames(tester, 'more_settings', n, 18);
    await tester.tap(find.byKey(const Key('editor_more')));
    n = await frames(tester, 'more_settings', n, 18);
    await tester.pumpAndSettle();
    await unmount(tester);
  }, skip: !rendersScreenshots);

  testWidgets('the Modulate sheet opens over the editor and closes', (
    tester,
  ) async {
    await seed(tester, 'InstrumentMeld');
    await pumpInstruments(tester, rig);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_edit_sound'))),
    );
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('editor_tab_filters'))),
    );
    final target = RegExp('^ModulationConnections/(.+)/ModulationAmounts')
        .firstMatch(meldAmount('modEnvA', 'filterFrequency'))!
        .group(1)!;
    final tile = find.byKey(Key('editor_control_$target'));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await act(tester, () => tester.tap(tile));
    var n = await frames(tester, 'modulate', 0, 6);
    await tester.tap(find.byKey(const Key('editor_modulate')));
    n = await frames(tester, 'modulate', n, 30);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('editor_modulate_modEnvA'))),
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/instrument_editor_modulate.png'),
    );
    n = await frames(tester, 'modulate', n, 6);
    await tester.tap(find.byKey(const Key('editor_modulate_done')));
    n = await frames(tester, 'modulate', n, 24);
    await tester.pumpAndSettle();
    await unmount(tester);
  }, skip: !rendersScreenshots);

  for (final (device, locale) in const [
    ('InstrumentVector', Locale('en')),
    ('InstrumentVector', Locale('es')),
    ('InstrumentMeld', Locale('en')),
    ('UltraAnalog', Locale('en')),
  ]) {
    final name = locale.languageCode == 'en' ? device : '${device}_es';
    testWidgets('$name oscillators as cards', (tester) async {
      await seed(tester, device);
      await pumpInstruments(tester, rig, locale: locale);
      await act(
        tester,
        () => tester.tap(find.byKey(const Key('instruments_edit_sound'))),
      );
      await act(
        tester,
        () => tester.tap(find.byKey(const Key('editor_tab_oscillators'))),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/instrument_editor_osc_$name.png'),
      );
      await unmount(tester);
    }, skip: !rendersScreenshots);
  }

  testWidgets('a wave icon and the On switch', (tester) async {
    await seed(tester, 'UltraAnalog');
    await pumpInstruments(tester, rig);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_edit_sound'))),
    );
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('editor_tab_oscillators'))),
    );
    var n = await frames(tester, 'oscillators', 0, 6);
    await commit(tester, 'editor_wave_SignalChain1/OscillatorWaveShape_saw');
    n = await frames(tester, 'oscillators', n, 18);
    await commit(tester, 'editor_control_NoiseToggle');
    n = await frames(tester, 'oscillators', n, 18);
    await commit(tester, 'editor_control_NoiseToggle');
    n = await frames(tester, 'oscillators', n, 18);
    await tester.pumpAndSettle();
    await unmount(tester);
  }, skip: !rendersScreenshots);
}
