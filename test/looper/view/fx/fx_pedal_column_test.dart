import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/fx/fx_rack_editor.dart';

import '../../../helpers/helpers.dart';

void main() {
  group('FxPedalColumn', () {
    Future<void> pump(WidgetTester tester, BuiltInEffect effect) =>
        tester.pumpApp(
          Center(
            child: FxPedalColumn(
              effect: effect,
              onTogglePower: () {},
              onParam: (_, _) {},
            ),
          ),
        );

    testWidgets("a rack's EQ shows the controls its rack shows, under its "
        'names', (tester) async {
      final module = kFxModules.firstWhere((m) => m.name == 'Four-band EQ');
      final drum = fxModuleEntry(
        module,
        const FxPreset(
          family: 'Drum Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {
            'EQ': 1,
            'EQ Low': 0.5,
            'EQ Mid': 0.5,
            'EQ Mid Freq': 0.5,
            'EQ High': 0.5,
          },
        ),
      );
      await pump(tester, drum);

      for (final i in [1, 4, 5, 10]) {
        expect(find.byKey(Key('fx_pedal_param_$i')), findsOneWidget);
      }
      expect(find.byKey(const Key('fx_pedal_param_0')), findsNothing);
      expect(find.byKey(const Key('fx_pedal_param_14')), findsNothing);
      expect(find.text('Mid'), findsOneWidget);
      expect(find.text('Mid freq'), findsOneWidget);
      expect(find.text('Lo mid'), findsNothing);
      // The kind's own units.
      expect(find.text('0.0 dB'), findsNWidgets(3));
    });

    testWidgets('the Harmonizer shows what its mode reads, and follows the '
        'mode', (tester) async {
      final params = TrackEffectType.harmonizer.params;
      Finder param(String key) {
        final index = params.indexWhere((p) => p.key == key);
        return find.byKey(Key('fx_pedal_param_$index'));
      }

      final scale = BuiltInEffect(type: TrackEffectType.harmonizer);
      await pump(tester, scale);

      expect(param('harm_key'), findsOneWidget);
      expect(param('voice_1_interval'), findsOneWidget);
      expect(param('voice_1_chord_interval'), findsNothing);
      // Only Auto is short of something: it does not follow chords yet.
      const note = Key('fx_harmonizer_auto_note');
      expect(find.byKey(note), findsNothing);

      await pump(
        tester,
        BuiltInEffect(
          type: TrackEffectType.harmonizer,
          params: [0, ...scale.params.skip(1)],
        ),
      );

      expect(param('harm_mode'), findsOneWidget);
      expect(param('harm_key'), findsNothing);
      expect(param('harm_scale'), findsNothing);
      expect(param('voice_1_interval'), findsNothing);
      expect(param('voice_1_chord_interval'), findsOneWidget);
      expect(find.byKey(note), findsOneWidget);
    });

    testWidgets("a tap on the Harmonizer's mode keeps what the other mode "
        'sings', (tester) async {
      final params = TrackEffectType.harmonizer.params;
      int indexOf(String key) => params.indexWhere((p) => p.key == key);
      // Scale, with every control off its default.
      var effect = BuiltInEffect(
        type: TrackEffectType.harmonizer,
        params: [
          for (final p in params)
            if (p.defaultValue > 0.5) 0.25 else 0.75,
        ]..[indexOf('harm_mode')] = 1,
      );
      final start = effect.params;
      await tester.pumpApp(
        StatefulBuilder(
          builder: (context, setState) => Center(
            child: FxPedalColumn(
              effect: effect,
              onTogglePower: () {},
              onParam: (index, value) => setState(
                () => effect = effect.copyWith(
                  params: [...effect.params]..[index] = value,
                ),
              ),
            ),
          ),
        ),
      );

      Future<void> pick(int mode) async {
        // Buttons when the names fit, else a dropdown: the test font is wide,
        // and another suite in the same run may have loaded the real one.
        final dropdown = find.byKey(const Key('fx_choice_harm_mode'));
        if (dropdown.evaluate().isNotEmpty) {
          await tester.tap(dropdown);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(Key('fx_choice_harm_mode_$mode')));
        await tester.pumpAndSettle();
      }

      await pick(0);
      expect(
        find.byKey(Key('fx_pedal_param_${indexOf('voice_1_interval')}')),
        findsNothing,
      );
      expect(effect.params, [...start]..[indexOf('harm_mode')] = 0);

      await pick(1);
      expect(
        find.byKey(Key('fx_pedal_param_${indexOf('voice_1_interval')}')),
        findsOneWidget,
      );
      expect(effect.params, start);
    });

    testWidgets('an EQ that is not a rack module shows every parameter', (
      tester,
    ) async {
      await pump(tester, BuiltInEffect(type: TrackEffectType.eq));

      expect(find.byKey(const Key('fx_pedal_param_0')), findsOneWidget);
      expect(find.text('Low cut'), findsOneWidget);
    });
  });
}
