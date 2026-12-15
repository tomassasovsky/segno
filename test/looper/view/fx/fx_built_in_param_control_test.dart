import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/fx/fx_editor_parts.dart';
import 'package:segno/looper/view/loop_settings/loop_select.dart';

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
      expect(select.items, hasLength(12));
      expect(select.value, 5);
      select.onSelected(0); // the rack's first room
      expect(reported.single, closeTo(4 / 15, 1e-9));
    });
  });
}
