import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/view/fx/fx_editor_parts.dart';
import 'package:segno/looper/view/loop_settings/loop_select.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';

import '../../../helpers/double_tap.dart';
import '../../../helpers/helpers.dart';

/// A Vocal Rack Pitch Shift entry at +7 semitones.
BuiltInEffect _pitchShift() => fxModuleEntry(
  kFxModules.firstWhere((m) => m.name == 'Pitch shift'),
  const FxPreset(
    family: 'Vocal Rack',
    name: 'p',
    id: 'p',
    type: 0,
    params: {'Pitch': 1, 'Pitch Shift': 0.791666686534882, 'Pitch Mix': 1},
  ),
);

/// The value text [FxBuiltInParamControl] prints for parameter [index] of
/// [effect].
Future<String> _valueText(
  WidgetTester tester,
  BuiltInEffect effect,
  int index,
) async {
  await tester.pumpApp(
    Material(
      child: FxBuiltInParamControl(
        effect: effect,
        index: index,
        width: 493,
        onChanged: (_) {},
      ),
    ),
  );
  return tester.widget<FxParamControl>(find.byType(FxParamControl)).valueText;
}

void main() {
  group('FxBuiltInParamControl', () {
    testWidgets('a plain built-in reads in its units', (tester) async {
      final effect = BuiltInEffect(
        type: TrackEffectType.delay,
        params: const [0.35, 0.35, 0.35],
      );

      expect(await _valueText(tester, effect, 0), '350 ms');
    });

    testWidgets("a module built onto a built-in reads in the built-in's "
        'units, which are what it plays', (tester) async {
      final effect = BuiltInEffect(
        type: TrackEffectType.delay,
        params: const [0.35, 0.35, 0.35],
        module: 'Delay',
      );

      expect(await _valueText(tester, effect, 0), '350 ms');
    });

    testWidgets("a Looper X kind's module reads in the module's own units", (
      tester,
    ) async {
      final effect = BuiltInEffect(
        type: TrackEffectType.eq,
        module: 'Four-band EQ',
        params: [for (final p in TrackEffectType.eq.params) p.defaultValue]
          ..[1] = 0.75,
      );

      expect(await _valueText(tester, effect, 1), '9.0 dB');
    });

    testWidgets("an EQ's mid frequency reads on the Looper X's range", (
      tester,
    ) async {
      final effect = BuiltInEffect(
        type: TrackEffectType.eq,
        module: 'Four-band EQ',
        params: [for (final p in TrackEffectType.eq.params) p.defaultValue]
          ..[5] = 0.5,
      );

      expect(await _valueText(tester, effect, 5), '566 Hz'); // 40..8000 Hz
    });

    testWidgets('the Pitch Shift reads in semitones', (tester) async {
      expect(await _valueText(tester, _pitchShift(), 0), '+7 st');
    });

    testWidgets("a Drum Rack Reverb's ER room works on the rack's rooms and "
        "reports the kind's setting", (tester) async {
      final effect = fxModuleEntry(
        kFxModules.firstWhere((m) => m.name == 'Reverb'),
        const FxPreset(
          family: 'Drum Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {'Rev ER': 5 / 14},
        ),
      );
      final reported = <double>[];
      await tester.pumpApp(
        Material(
          child: FxBuiltInParamControl(
            effect: effect,
            index: 2,
            width: 493,
            onChanged: reported.add,
          ),
        ),
      );

      final select = tester.widget<LoopSelect<int>>(
        find.byType(LoopSelect<int>),
      );
      expect(select.items, hasLength(15));
      expect(select.value, 5);
      select.onSelected(0); // the rack's first room
      expect(reported.single, closeTo(4 / 18, 1e-9));
    });

    testWidgets('a double tap writes the shown default once, after a drag '
        'and with no value between', (tester) async {
      var effect = BuiltInEffect(
        type: TrackEffectType.delay,
        params: [for (final p in TrackEffectType.delay.params) p.defaultValue],
      );
      final written = <double>[];
      await tester.pumpApp(
        Material(
          child: StatefulBuilder(
            builder: (context, setState) => FxBuiltInParamControl(
              effect: effect,
              index: 0,
              width: 493,
              onChanged: (v) {
                written.add(v);
                setState(
                  () => effect = BuiltInEffect(
                    type: effect.type,
                    params: [...effect.params]..[0] = v,
                  ),
                );
              },
            ),
          ),
        ),
      );
      final slider = find.byType(LoopSlider);
      await tester.drag(slider, const Offset(150, 0));
      await tester.pumpAndSettle();
      final start = TrackEffectType.delay.params[0].defaultValue;
      expect(effect.params[0], isNot(closeTo(start, 0.05)));
      written.clear();

      await doubleTap(tester, slider);
      expect(written, [start]);
    });

    testWidgets('on every slider a rack offers, a double tap takes the '
        'default the rack shows', (tester) async {
      var sliders = 0;
      for (final module in kFxModules) {
        for (final family in kFxModuleVariants[module.name]!.keys) {
          final entry = fxModuleEntry(
            module,
            FxPreset(
              family: family,
              name: 'p',
              id: 'p',
              type: 0,
              params: const {},
            ),
          );
          for (final i in fxEntryControls(entry).params) {
            final shown = fxEntryParam(entry, i);
            if (fxParamIsChoice(shown)) continue;
            sliders++;
            final written = <double>[];
            await tester.pumpApp(
              Material(
                child: FxBuiltInParamControl(
                  effect: entry,
                  index: i,
                  width: 493,
                  onChanged: written.add,
                ),
              ),
            );
            await doubleTap(tester, find.byType(LoopSlider));
            expect(written, [
              fxEntryKindSetting(entry, i, shown.defaultValue),
            ], reason: '$family ${module.name} ${shown.key}');
          }
        }
      }
      expect(sliders, greaterThan(50));
    });
  });

  testWidgets('a double tap centres the balance', (tester) async {
    final written = <double>[];
    await tester.pumpApp(
      Material(
        child: FxBalanceControl(
          label: 'Balance',
          value: -0.6,
          onChanged: written.add,
        ),
      ),
    );
    await doubleTap(tester, find.byKey(const Key('fx_balance')));
    expect(written, [FxChannels.defaults.placement]);
  });
}
