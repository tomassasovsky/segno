import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/instruments/view/board_keys.dart';
import 'package:segno/instruments/view/device_editor_page.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/instruments/view/operator_editor_layout.dart';
import 'package:segno/instruments/view/operator_wave_panel.dart';
import 'package:segno_engine/segno_engine.dart' show InstrumentDevice;

import '../../helpers/text_fit.dart';
import '../helpers/ableton_presets.dart';
import '../helpers/instruments_harness.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;
  late AbletonSound glassSub;

  setUp(() async {
    rig = InstrumentsRig();
    rig.engine.simulatedDeviceDefaults[InstrumentDevice.drift] = List.filled(
      InstrumentDevice.drift.params,
      0.75,
    );
    await rig.start();
    glassSub = driftSoundOf(
      rig.instruments.parametersOfDevice('Drift'),
      bassPresets[2],
    );
    await rig.settings.addAbletonPreset(sound: glassSub, name: 'Synth bass');
    await rig.tick();
  });

  tearDown(() => rig.dispose());

  void testPage(String description, Future<void> Function(WidgetTester) body) =>
      testWidgets(description, (tester) async {
        try {
          await body(tester);
        } finally {
          await unmount(tester);
        }
      });

  String text(WidgetTester tester, String key) => (tester.widget(
    find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText)),
  ) as RichText).text.toPlainText();

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(Key(key)));
    await tester.pumpAndSettle();
    await act(tester, () => tester.tap(find.byKey(Key(key))));
  }

  Future<void> tapBack(WidgetTester tester) =>
      act(tester, () => tester.tap(find.byKey(const Key('editor_back'))));

  double stored(String name) =>
      (rig.stored.instruments.single.sound as AbletonSound).values[name]!;

  Finder control(String parameter) =>
      find.byKey(Key('editor_control_$parameter'));

  Future<void> openEditor(WidgetTester tester, {Locale? locale}) async {
    await pumpInstruments(tester, rig, locale: locale);
    await tapKey(tester, 'instruments_edit_sound');
    expect(find.byType(DeviceEditorPage), findsOneWidget);
  }

  /// Drags [parameter]'s tile [dx] to the right, held until [up]. The tile
  /// is scrolled into sight first: a tile half under the head takes no
  /// touch at its middle.
  Future<TestGesture> drag(
    WidgetTester tester,
    String parameter, {
    double dx = 80,
  }) async {
    await tester.ensureVisible(control(parameter));
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(control(parameter)),
    );
    await gesture.moveBy(Offset(dx / 4, 0));
    await gesture.moveBy(Offset(dx * 3 / 4, 0));
    await tester.pump();
    return gesture;
  }

  /// Turns the encoder [delta] detents and waits for the save, where the
  /// rig's futures and the encoder's timer run.
  Future<void> turn(WidgetTester tester, int delta) => act(tester, () async {
    final target = FocusManager.instance.primaryFocus!.context!;
    Actions.invoke(target, EncoderTurnIntent(delta));
    await Future<void>.delayed(
      EditorEncoder.settleAfter + const Duration(milliseconds: 50),
    );
  });

  testPage('Edit sound opens the editor on Main; Done returns', (tester) async {
    await openEditor(tester);
    expect(text(tester, 'editor_title'), 'Glass Sub');
    expect(text(tester, 'editor_subtitle'), 'Drift · Synth bass');
    for (final tab in [
      'Main',
      'Oscillators',
      'Mixer',
      'Filter',
      'Envelopes',
      'LFO',
      'Mod matrix',
      'Voice',
    ]) {
      expect(find.text(tab), findsOneWidget, reason: tab);
    }
    // Main: the filter drawn beside eight tiles, each named by its section.
    expect(find.byKey(const Key('editor_picture')), findsOneWidget);
    expect(find.byType(EditorTile), findsNWidgets(8));
    expect(find.byType(BoardKeys), findsOneWidget);
    expect(text(tester, 'editor_feedback'), 'Touch a control to turn it');
    // Why it may be silent shows on the strip until a control is touched.
    expect(text(tester, 'editor_reasons'), 'No controller assigned');
    expect(
      tester.widget<BoardButton>(find.byKey(const Key('editor_revert'))).onTap,
      isNull,
    );
    await tapKey(tester, 'editor_done');
    expect(find.byType(DeviceEditorPage), findsNothing);
    expect(find.byKey(const Key('instruments_edit_sound')), findsOneWidget);
    await tapKey(tester, 'instruments_edit_sound');
    await tapBack(tester);
    expect(find.byType(DeviceEditorPage), findsNothing);
  });

  testPage('a tile is heard while dragged and saved when let go', (
    tester,
  ) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_oscillators');
    final before = stored('Oscillator1_Shape');
    final gesture = await drag(tester, 'Oscillator1_Shape');
    expect(text(tester, 'editor_feedback'), 'Oscillator 1 · Shape');
    expect(rig.instruments.state.deviceDrafts, isNotEmpty);
    expect(stored('Oscillator1_Shape'), before);
    await act(tester, gesture.up);
    expect(stored('Oscillator1_Shape'), greaterThan(before));
    expect(rig.instruments.state.deviceDrafts, isEmpty);
    expect(text(tester, 'editor_subtitle'), 'Drift · edited');
  });

  testPage('the encoder turns the tile touched last; its push resets it', (
    tester,
  ) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_oscillators');
    final parameter = rig.instruments
        .parametersOfDevice('Drift')
        .firstWhere((p) => p.name == 'Oscillator1_Shape');
    final before = stored(parameter.name);
    await tapKey(tester, 'editor_control_Oscillator1_Shape');
    expect(text(tester, 'editor_feedback'), 'Oscillator 1 · Shape');
    expect(text(tester, 'editor_reasons'), 'Turn to change · push to reset');
    await turn(tester, 3);
    expect(stored(parameter.name), greaterThan(before));
    await act(
      tester,
      () async => Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const ActivateIntent(),
      ),
    );
    expect(stored(parameter.name), parameter.defaultValue);
  });

  testPage('a double tap saves the default of the parameter', (tester) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_oscillators');
    final parameter = rig.instruments
        .parametersOfDevice('Drift')
        .firstWhere((p) => p.name == 'Oscillator1_Shape');
    expect(stored(parameter.name), isNot(parameter.defaultValue));
    await tester.tap(control(parameter.name));
    await tester.pump(const Duration(milliseconds: 100));
    await act(tester, () => tester.tap(control(parameter.name)));
    expect(stored(parameter.name), parameter.defaultValue);
    expect(rig.instruments.state.deviceDrafts, isEmpty);
  });

  testPage('Revert puts back the sound as the editor opened', (tester) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_oscillators');
    final before = stored('Oscillator1_Shape');
    await act(tester, (await drag(tester, 'Oscillator1_Shape')).up);
    expect(stored('Oscillator1_Shape'), isNot(before));
    await tapKey(tester, 'editor_revert');
    expect(stored('Oscillator1_Shape'), before);
    expect(text(tester, 'editor_subtitle'), 'Drift · Synth bass');
  });

  testPage('a rate mode shows only its own control', (tester) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_lfo');
    // A quarter up 0..3 settles on 1: Time.
    expect(stored('Lfo_Mode'), 1);
    expect(control('Lfo_Time'), findsOneWidget);
    expect(control('Lfo_Rate'), findsNothing);
    expect(control('Lfo_Ratio'), findsNothing);
    expect(control('Lfo_SyncedRate'), findsNothing);
    await tapKey(tester, 'editor_option_Lfo_Mode_3');
    expect(stored('Lfo_Mode'), 3);
    expect(control('Lfo_SyncedRate'), findsOneWidget);
    expect(control('Lfo_Time'), findsNothing);
    // Synced rates are named by their note value.
    await tapKey(tester, 'editor_control_Lfo_SyncedRate');
    for (final name in ['8 bars', '1.5 bars', '1/2 D', '1/4 T', '5/16']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    await tapKey(tester, 'pedal_choice_12');
    expect(stored('Lfo_SyncedRate'), 12);
    expect(
      find.descendant(
        of: control('Lfo_SyncedRate'),
        matching: find.text('1/4'),
      ),
      findsOneWidget,
    );
    // The cycling envelope's own rate mode works the same way.
    await tapKey(tester, 'editor_tab_envelopes');
    await tapKey(tester, 'editor_option_CyclingEnvelope_Mode_0');
    expect(control('CyclingEnvelope_Rate'), findsOneWidget);
    expect(control('CyclingEnvelope_Time'), findsNothing);
  });

  testPage('pickers, check squares and steppers save at once', (tester) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_lfo');
    await tapKey(tester, 'editor_control_Lfo_Shape');
    expect(find.text('Random smooth'), findsOneWidget);
    await tapKey(tester, 'pedal_choice_2');
    expect(stored('Lfo_Shape'), 2);
    final retrigger = stored('Lfo_Retrigger');
    await tapKey(tester, 'editor_control_Lfo_Retrigger');
    expect(stored('Lfo_Retrigger'), 1 - retrigger);

    await tapKey(tester, 'editor_tab_voice');
    await tapKey(tester, 'editor_control_Global_VoiceCount');
    await tapKey(tester, 'pedal_choice_4');
    expect(stored('Global_VoiceCount'), 4);
    expect(
      find.descendant(
        of: control('Global_VoiceCount'),
        matching: find.text('32'),
      ),
      findsOneWidget,
    );

    await tapKey(tester, 'editor_tab_oscillators');
    final octave = stored('Oscillator1_Transpose');
    await tapKey(tester, 'editor_control_Oscillator1_Transpose');
    await turn(tester, 1);
    expect(stored('Oscillator1_Transpose'), octave + 1);
  });

  testPage('the editor closes once the instrument plays another sound', (
    tester,
  ) async {
    await openEditor(tester);
    await act(
      tester,
      () => rig.settings.chooseSound(rig.stored.instruments.single.id, 'keys'),
    );
    expect(find.byType(DeviceEditorPage), findsNothing);
  });

  testPage('removing the instrument with an option list open closes both', (
    tester,
  ) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_lfo');
    await tapKey(tester, 'editor_control_Lfo_Shape');
    expect(find.byKey(const Key('pedal_choice_0')), findsOneWidget);
    await act(
      tester,
      () => rig.settings.chooseSound(rig.stored.instruments.single.id, 'keys'),
    );
    expect(find.byKey(const Key('pedal_choice_0')), findsNothing);
    expect(find.byType(DeviceEditorPage), findsNothing);
    expect(find.byKey(const Key('instruments_add')), findsOneWidget);
  });

  testPage('a tile dragged when its tab or rate mode changes is dropped', (
    tester,
  ) async {
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_oscillators');
    final before = stored('Oscillator1_Shape');
    final shape = await drag(tester, 'Oscillator1_Shape');
    expect(rig.instruments.state.deviceDrafts, isNotEmpty);
    await tapKey(tester, 'editor_tab_mixer');
    expect(rig.instruments.state.deviceDrafts, isEmpty);
    await act(tester, shape.up);
    expect(stored('Oscillator1_Shape'), before);

    await tapKey(tester, 'editor_tab_lfo');
    final time = stored('Lfo_Time');
    final rate = await drag(tester, 'Lfo_Time');
    await tapKey(tester, 'editor_option_Lfo_Mode_0');
    await act(tester, rate.up);
    expect(stored('Lfo_Mode'), 0);
    expect(stored('Lfo_Time'), time);
    expect(rig.instruments.state.deviceDrafts, isEmpty);

    // A control the new mode keeps goes on moving, and is saved when let go.
    final amount = stored('Lfo_Amount');
    final kept = await drag(tester, 'Lfo_Amount');
    await tapKey(tester, 'editor_option_Lfo_Mode_2');
    expect(stored('Lfo_Mode'), 2);
    await kept.moveBy(const Offset(10, 0));
    await tester.pump();
    await act(tester, kept.up);
    expect(stored('Lfo_Amount'), isNot(amount));
    expect(rig.instruments.state.deviceDrafts, isEmpty);
  });

  testPage('a tile reads as a slider that steps both ways', (tester) async {
    final semantics = tester.ensureSemantics();
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_oscillators');
    final node = tester.getSemantics(control('Oscillator1_Shape'));
    expect(
      node,
      matchesSemantics(
        label: 'Shape',
        isSlider: true,
        isFocusable: true,
        hasIncreaseAction: true,
        hasDecreaseAction: true,
        hasFocusAction: true,
        value: node.value,
        increasedValue: node.increasedValue,
        decreasedValue: node.decreasedValue,
      ),
    );
    semantics.dispose();
  });

  testPage("Electric's editor edits and saves its own settings", (
    tester,
  ) async {
    await act(
      tester,
      () => rig.settings.chooseAbletonPreset(
        rig.stored.instruments.single.id,
        AbletonSound(
          device: 'LoungeLizard',
          presetName: 'Soft Tines',
          values: {
            for (final p in rig.instruments.parametersOfDevice('LoungeLizard'))
              p.name: p.settle((p.min + p.max) / 2),
          },
        ),
      ),
    );
    await openEditor(tester);
    expect(text(tester, 'editor_title'), 'Soft Tines');
    expect(text(tester, 'editor_subtitle'), 'Electric · Synth bass');
    await tapKey(tester, 'editor_tab_mallet');
    expect(control('MalletStiffness'), findsOneWidget);

    await tapKey(tester, 'editor_tab_damperPickup');
    await tapKey(tester, 'editor_option_PickupModel_0');
    expect(stored('PickupModel'), 0);
    await tapKey(tester, 'editor_option_PickupModel_1');
    expect(stored('PickupModel'), 1);

    await tapKey(tester, 'editor_tab_voice');
    expect(find.text('0 st'), findsOneWidget);
    await tapKey(tester, 'editor_control_KeyboardTranspose');
    await turn(tester, 1);
    expect(stored('KeyboardTranspose'), 13);
    expect(find.text('+1 st'), findsOneWidget);
    // Two voices at least: the third choice is four.
    await tapKey(tester, 'editor_control_Polyphony');
    await tapKey(tester, 'pedal_choice_2');
    expect(stored('Polyphony'), 2);
    expect(
      find.descendant(of: control('Polyphony'), matching: find.text('4')),
      findsOneWidget,
    );
  });

  testPage('More settings adds the rest of a tab, from tab to tab', (
    tester,
  ) async {
    await openEditor(tester);
    // Every setting of Drift shows already.
    await tapKey(tester, 'editor_tab_oscillators');
    expect(find.byKey(const Key('editor_more')), findsNothing);
    await tapBack(tester);
    await act(
      tester,
      () => rig.settings.chooseAbletonPreset(
        rig.stored.instruments.single.id,
        editorSound(
          'StringStudio',
          rig.instruments.parametersOfDevice('StringStudio'),
        ),
      ),
    );
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_exciter');
    expect(control('ExcitatorStiffnessKbdMod'), findsNothing);
    expect(control('GeoExcitatorAbsolute'), findsNothing);

    await tapKey(tester, 'editor_more');
    expect(find.text('Fewer settings'), findsOneWidget);
    expect(control('ExcitatorStiffnessKbdMod'), findsOneWidget);
    final fixed = stored('GeoExcitatorAbsolute');
    await tester.ensureVisible(control('GeoExcitatorAbsolute'));
    await tapKey(tester, 'editor_control_GeoExcitatorAbsolute');
    expect(stored('GeoExcitatorAbsolute'), 1 - fixed);

    // The body has nothing more; the tab after it is still open.
    await tapKey(tester, 'editor_tab_body');
    expect(find.byKey(const Key('editor_more')), findsNothing);
    await tapKey(tester, 'editor_tab_filter');
    await tester.ensureVisible(control('FilterQFactorEnvMod'));
    await tester.pumpAndSettle();
    expect(control('FilterQFactorEnvMod'), findsOneWidget);

    // A tile dragged when Fewer settings hides it is dropped.
    final before = stored('FilterQFactorEnvMod');
    final held = await drag(tester, 'FilterQFactorEnvMod');
    expect(rig.instruments.state.deviceDrafts, isNotEmpty);
    await tapKey(tester, 'editor_more');
    await held.up();
    await tester.pump();
    expect(rig.instruments.state.deviceDrafts, isEmpty);
    expect(control('FilterQFactorEnvMod'), findsNothing);
    expect(stored('FilterQFactorEnvMod'), before);
  });

  testPage('a long tab scrolls by touch, and focus keeps tiles in sight', (
    tester,
  ) async {
    await act(
      tester,
      () => rig.settings.chooseAbletonPreset(
        rig.stored.instruments.single.id,
        editorSound(
          'StringStudio',
          rig.instruments.parametersOfDevice('StringStudio'),
        ),
      ),
    );
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_string');
    await tapKey(tester, 'editor_more');
    final panel = tester.getRect(find.byType(EditorScroll).last);
    bool visible(Rect rect) =>
        rect.top >= panel.top - 1 && rect.bottom <= panel.bottom + 1;
    Rect last() => tester.getRect(control('GeoDamperVelModulation'));
    expect(visible(last()), isFalse);

    // A drag up that starts on a tile scrolls and leaves its value.
    final decay = stored('StringDecay');
    await tester.drag(control('StringDecay'), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(visible(last()), isTrue);
    expect(stored('StringDecay'), decay);
    await tapKey(tester, 'editor_tab_filter');
    await tapKey(tester, 'editor_tab_string');

    // Moving the focus down the tab brings each tile into sight.
    final focused = <String>{};
    for (var step = 0; step < 60; step++) {
      FocusManager.instance.primaryFocus!.nextFocus();
      await tester.pumpAndSettle();
      final at = FocusManager.instance.primaryFocus!;
      String? name;
      at.context!.visitAncestorElements((e) {
        final key = e.widget.key;
        if (key is ValueKey<String> &&
            key.value.startsWith('editor_control_')) {
          name = key.value.substring('editor_control_'.length);
        }
        return name == null;
      });
      if (name == null) continue;
      focused.add(name!);
      expect(visible(tester.getRect(control(name!))), isTrue, reason: name);
      // The last tile: one more step would go round to the first.
      if (name == 'GeoDamperVelModulation') break;
    }
    expect(
      focused,
      containsAll([
        'StringDecay',
        'DamperMassKbdMod',
        'GeoDamperVelModulation',
      ]),
    );
  });

  Future<void> openDevice(
    WidgetTester tester,
    String device, {
    Locale? locale,
  }) async {
    await act(
      tester,
      () => rig.settings.chooseAbletonPreset(
        rig.stored.instruments.single.id,
        editorSound(device, rig.instruments.parametersOfDevice(device)),
      ),
    );
    await openEditor(tester, locale: locale);
  }

  double storedOrZero(String name) =>
      (rig.stored.instruments.single.sound as AbletonSound).values[name] ?? 0;

  group('the drawn wave', () {
    Finder bars() => find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_BarsPainter',
    );

    /// The middle of bar [k] of [of], at [level]: the bars leave 20 px over
    /// them for the knob and 40 under them for their numbers.
    Offset at(WidgetTester tester, int k, double level, {int of = 32}) {
      final rect = tester.getRect(bars());
      return Offset(
        rect.left + rect.width * (k + 0.5) / of,
        rect.top + 20 + (rect.height - 60) * (1 - level),
      );
    }

    List<double> levels(int oscillator) => [
      for (var k = 0; k < 64; k++)
        storedOrZero(operatorHarmonic(oscillator, k)),
    ];

    testPage('one finger sets every bar it crosses, and Undo puts them back', (
      tester,
    ) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      expect(find.byType(OperatorWavePanel), findsOneWidget);
      final before = levels(0);

      final gesture = await tester.startGesture(at(tester, 4, 0.2));
      // One event over four bars: those between take the line.
      await gesture.moveTo(at(tester, 8, 0.6));
      await tester.pump();
      expect(levels(0), before);
      expect(
        rig
            .instruments
            .state
            .deviceDrafts
            .values
            .single
            .values[operatorHarmonic(0, 6)],
        closeTo(0.4, 0.02),
      );
      expect(text(tester, 'editor_feedback'), 'Harmonic 9');
      // A second finger draws nothing.
      final other = await tester.startGesture(at(tester, 20, 0.9), pointer: 7);
      await act(tester, other.up);
      await act(tester, gesture.up);

      final after = levels(0);
      for (final (k, level) in const [
        (4, 0.2),
        (5, 0.3),
        (6, 0.4),
        (7, 0.5),
        (8, 0.6),
      ]) {
        expect(after[k], closeTo(level, 0.02), reason: '$k');
      }
      expect(after.take(4), before.take(4));
      expect(after.skip(9), before.skip(9));

      await tapKey(tester, 'editor_wave_undo');
      expect(levels(0), before);
      // Nothing is left to undo: the undo is not a change of its own.
      expect(
        tester
            .widget<BoardButton>(find.byKey(const Key('editor_wave_undo')))
            .onTap,
        isNull,
      );
    });

    testPage('the encoder turns the harmonic touched last, and is undone too', (
      tester,
    ) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      await act(tester, () => tester.tapAt(at(tester, 10, 0.5)));
      final name = operatorHarmonic(0, 10);
      expect(storedOrZero(name), closeTo(0.5, 0.02));
      expect(text(tester, 'editor_feedback'), 'Harmonic 11');
      await turn(tester, 5);
      expect(storedOrZero(name), isNot(closeTo(0.5, 0.02)));
      await tapKey(tester, 'editor_wave_undo');
      expect(storedOrZero(name), closeTo(0.5, 0.02));
      // The arrow keys choose another bar for it.
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pump();
      expect(text(tester, 'editor_feedback'), 'Harmonic 14');
    });

    testPage('the push sets the harmonic touched last to nothing', (
      tester,
    ) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      await act(tester, () => tester.tapAt(at(tester, 10, 0.5)));
      final name = operatorHarmonic(0, 10);
      expect(storedOrZero(name), closeTo(0.5, 0.02));
      await act(
        tester,
        () async => Actions.invoke(
          FocusManager.instance.primaryFocus!.context!,
          const ActivateIntent(),
        ),
      );
      expect(storedOrZero(name), 0);
    });

    testPage('a wave its oscillator does not play says so', (tester) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      expect(find.byKey(const Key('editor_wave_unheard')), findsNothing);
      await tapKey(tester, 'editor_wave_B');
      expect(
        text(tester, 'editor_wave_unheard'),
        startsWith('Oscillator B plays '),
      );
      final before = levels(1);
      await act(tester, () => tester.tapAt(at(tester, 2, 0.9)));
      expect(levels(1), before);
      await tapKey(tester, 'editor_wave_use');
      expect(stored(operatorWaveForm(1)), operatorDrawnWave);
      expect(find.byKey(const Key('editor_wave_unheard')), findsNothing);
      await act(tester, () => tester.tapAt(at(tester, 2, 0.9)));
      expect(levels(1)[2], closeTo(0.9, 0.02));
    });

    testPage('leaving while a finger draws leaves the saved wave', (
      tester,
    ) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      final before = levels(0);
      final gesture = await tester.startGesture(at(tester, 4, 0.1));
      await tester.pump();
      await tapKey(tester, 'editor_wave_B');
      await act(tester, gesture.up);
      expect(levels(0), before);
      expect(rig.instruments.state.deviceDrafts, isEmpty);
    });

    testPage('fewer harmonics keep the chosen one among them', (tester) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      await act(tester, () => tester.tapAt(at(tester, 30, 0.5)));
      await act(tester, () => tester.tap(find.text('16')));
      await act(tester, () => tester.tapAt(at(tester, 15, 0.7, of: 16)));
      expect(levels(0)[15], closeTo(0.7, 0.02));
      expect(levels(0)[30], closeTo(0.5, 0.02));
      expect(text(tester, 'editor_feedback'), 'Harmonic 16');
    });
  });

  group('the tab strip', () {
    setUpAll(loadBundledFonts);

    for (final device in ['InstrumentVector', 'InstrumentMeld']) {
      for (final locale in const [Locale('en'), Locale('es')]) {
        testPage('$device ${locale.languageCode}: seven tabs fit on a row '
            'of their own, nothing scrolled or cut', (tester) async {
          await openDevice(tester, device, locale: locale);
          // Oscillators has More settings, so every header button shows.
          await tapKey(tester, 'editor_tab_oscillators');
          final tabs = find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('editor_tab_'),
          );
          expect(tabs, findsNWidgets(7));
          final strip = tester.state<ScrollableState>(
            find
                .ancestor(of: tabs.first, matching: find.byType(Scrollable))
                .first,
          );
          final header = tester.getRect(find.byKey(const Key('editor_back')));
          for (final more in [false, true]) {
            if (more) await tapKey(tester, 'editor_more');
            expect(strip.position.maxScrollExtent, 0);
            for (final tab in tabs.evaluate()) {
              final rect = tester.getRect(find.byWidget(tab.widget));
              expect(rect.top, greaterThan(header.bottom));
              expect(rect.left, greaterThanOrEqualTo(24));
              expect(rect.right, lessThanOrEqualTo(1920 - 24));
            }
            // In the console's own fonts, no text is ellipsized or wider
            // than its box: a long row name (Octavas abajo) wraps instead.
            // Cards past the edge sit in the card row's scroll on purpose,
            // so a text outside that clip is not a cut.
            expect(
              clippedTexts(tester).where((t) => !t.contains('past the clip')),
              isEmpty,
            );
            for (final key in [
              'editor_more',
              'editor_revert',
              'editor_save_as',
              'editor_done',
            ]) {
              final rect = tester.getRect(find.byKey(Key(key)));
              expect(rect.right, lessThanOrEqualTo(1920 - 24), reason: key);
              expect(rect.bottom, lessThanOrEqualTo(header.bottom + 1));
            }
          }
        });
      }
    }

    testPage('a six-tab instrument keeps the strip in the header', (
      tester,
    ) async {
      await openDevice(tester, 'UltraAnalog');
      final tab = tester.getRect(find.byKey(const Key('editor_tab_main')));
      final back = tester.getRect(find.byKey(const Key('editor_back')));
      expect(tab.top, lessThan(back.bottom));
    });
  });

  group('Save as sound', () {
    testPage('adds a copy of the sound as it plays, and says so for a '
        'moment', (tester) async {
      await openDevice(tester, 'InstrumentMeld');
      final sound = rig.stored.instruments.single.sound as AbletonSound;
      expect(rig.settings.savedSounds, isEmpty);
      await tapKey(tester, 'editor_save_as');
      expect(text(tester, 'editor_save_as'), 'Saved');
      final saved = rig.settings.savedSounds.single;
      expect(saved.name, sound.presetName);
      expect(saved.sound.device, 'InstrumentMeld');
      expect(saved.sound.values, sound.values);
      // The label goes back after two seconds (the save's own timer runs
      // where the rig's file work does).
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2100)),
      );
      await tester.pumpAndSettle();
      expect(text(tester, 'editor_save_as'), 'Save as sound');
      // A second copy is numbered.
      await tapKey(tester, 'editor_save_as');
      expect(rig.settings.savedSounds.last.name, '${sound.presetName} 2');
    });
  });

  group('the Modulate sheet', () {
    /// The control [amount] moves.
    String targetOf(String amount) =>
        RegExp('^ModulationConnections/(.+)/ModulationAmounts')
            .firstMatch(amount)!
            .group(1)!;

    testPage('a modulated tile says MOD; Modulate lists its sources and '
        'the encoder turns one', (tester) async {
      await openDevice(tester, 'InstrumentMeld');
      final amount = meldAmount('modEnvA', 'filterFrequency');
      final target = targetOf(amount);
      await tapKey(tester, 'editor_tab_filters');
      expect(find.byKey(Key('editor_mod_$target')), findsOneWidget);
      // No Modulate before a control is touched.
      expect(find.byKey(const Key('editor_modulate')), findsNothing);
      await tapKey(tester, 'editor_control_$target');
      await tapKey(tester, 'editor_modulate');
      expect(find.byKey(const Key('editor_modulate_sheet')), findsOneWidget);
      expect(find.byKey(const Key('editor_modulate_modEnvA')), findsOneWidget);
      // Sources Segno does not read are not offered.
      expect(find.byKey(const Key('editor_modulate_noteBend')), findsNothing);
      final before = storedOrZero(amount);
      await tapKey(tester, 'editor_modulate_modEnvA');
      expect(text(tester, 'editor_feedback'), contains('Mod env A amount'));
      await turn(tester, 4);
      expect(storedOrZero(amount), isNot(before));
      // A short drag moves the amount a little from where it stands.
      final turned = storedOrZero(amount);
      await tester.runAsync(() async {
        await tester.timedDrag(
          find.byKey(const Key('editor_modulate_modEnvA')),
          const Offset(24, 0),
          const Duration(milliseconds: 200),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
      expect(storedOrZero(amount), greaterThan(turned));
      expect(storedOrZero(amount), lessThan(turned + 0.2));
      await tapKey(tester, 'editor_modulate_done');
      expect(find.byKey(const Key('editor_modulate_sheet')), findsNothing);
      // The encoder is the control's again.
      expect(find.byKey(const Key('editor_modulate')), findsOneWidget);
    });

    testPage('the push sets the source row the strip shows to nothing', (
      tester,
    ) async {
      await openDevice(tester, 'InstrumentMeld');
      final amount = meldAmount('modEnvA', 'filterFrequency');
      await tapKey(tester, 'editor_tab_filters');
      await tapKey(tester, 'editor_control_${targetOf(amount)}');
      await tapKey(tester, 'editor_modulate');
      await tapKey(tester, 'editor_modulate_modEnvA');
      expect(storedOrZero(amount), isNot(0));
      await act(
        tester,
        () async => Actions.invoke(
          FocusManager.instance.primaryFocus!.context!,
          const ActivateIntent(),
        ),
      );
      expect(storedOrZero(amount), 0);
    });
  });

  group('the oscillator cards', () {
    testPage('a wave icon picks the wave, and the switch turns it off', (
      tester,
    ) async {
      await openDevice(tester, 'UltraAnalog');
      await tapKey(tester, 'editor_tab_oscillators');
      const wave = 'SignalChain1/OscillatorWaveShape';
      expect(find.byKey(const Key('editor_osc_card_osc1')), findsOneWidget);
      expect(find.byKey(const Key('editor_osc_card_osc2')), findsOneWidget);
      await tapKey(tester, 'editor_wave_${wave}_saw');
      expect(storedOrZero(wave), 1);
      await tapKey(tester, 'editor_wave_${wave}_noise');
      expect(storedOrZero(wave), 3);
      await tapKey(tester, 'editor_control_NoiseToggle');
      expect(storedOrZero('NoiseToggle'), 0);
    });

    testPage("an oscillator's effect goes on in its card", (tester) async {
      await openDevice(tester, 'InstrumentVector');
      await tapKey(tester, 'editor_tab_oscillators');
      expect(find.byKey(const Key('editor_osc_card_osc1')), findsOneWidget);
      expect(find.byKey(const Key('editor_osc_card_osc1Effect')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('editor_osc_card_osc1')),
          matching: find.text('OSC 1 EFFECT'),
        ),
        findsOneWidget,
      );
    });
  });

  testPage("Sampler's modulation shows each amount's target", (tester) async {
    await openDevice(tester, 'MultiSampler');
    await tapKey(tester, 'editor_tab_modulation');
    const lfo = 'AuxLfos.0/Slot/Value/SimplerAuxLfo/ModDst/ModConnections';
    for (var i = 0; i < 2; i++) {
      final target = find.byKey(Key('editor_control_$lfo.$i/Connection'));
      final amount = control('$lfo.$i/Amount');
      expect(target, findsOneWidget);
      expect(amount, findsOneWidget);
      expect(
        tester.getTopLeft(target).dy,
        lessThan(tester.getTopLeft(amount).dy),
      );
    }
  });

  group("Meld's modulation", () {
    testPage('opens on a source in use, and lists what it moves', (
      tester,
    ) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      expect(text(tester, 'editor_mod_title'), 'Mod env A moves');
      expect(control(meldAmount('modEnvA', 'filterFrequency')), findsOneWidget);
      // Each source says how many controls it moves; MPE is not offered.
      expect(
        find.descendant(
          of: find.byKey(const Key('editor_mod_source_modEnvA')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('editor_mod_source_noteBend')), findsNothing);
      expect(find.byKey(const Key('editor_mod_source_slide')), findsNothing);
      await tapKey(tester, 'editor_mod_page_engineB');
      await tapKey(tester, 'editor_mod_source_modEnvA');
      expect(find.byKey(const Key('editor_mod_nothing')), findsOneWidget);
    });

    testPage('Remove sets an amount to zero; it stays until the source '
        'changes', (tester) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      await tapKey(tester, 'editor_mod_source_lfo1A');
      final pan = meldAmount('lfo1A', 'pan');
      expect(storedOrZero(pan), isNot(0));
      await tapKey(tester, 'editor_mod_remove_$pan');
      expect(storedOrZero(pan), 0);
      await tapKey(tester, 'editor_mod_source_modEnvA');
      await tapKey(tester, 'editor_mod_source_lfo1A');
      expect(control(pan), findsNothing);
    });

    testPage('Remove takes away a control added with Add', (tester) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      await tapKey(tester, 'editor_mod_source_random');
      final pitch = meldAmount('random', 'pitch');
      await tapKey(tester, 'editor_mod_add');
      await tapKey(tester, 'pedal_choice_$pitch');
      expect(control(pitch), findsOneWidget);
      await tapKey(tester, 'editor_mod_remove_$pitch');
      expect(control(pitch), findsNothing);
    });

    testPage('a modulation amount resets on the push', (tester) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      final amount = meldAmount('modEnvA', 'filterFrequency');
      expect(storedOrZero(amount), isNot(0));
      await tapKey(tester, 'editor_control_$amount');
      await act(
        tester,
        () async => Actions.invoke(
          FocusManager.instance.primaryFocus!.context!,
          const ActivateIntent(),
        ),
      );
      expect(storedOrZero(amount), 0);
    });

    testPage('a control is added for a source to move, then turned', (
      tester,
    ) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      await tapKey(tester, 'editor_mod_source_random');
      expect(text(tester, 'editor_mod_title'), 'Random moves');
      final pitch = meldAmount('random', 'pitch');
      expect(control(pitch), findsNothing);
      await tapKey(tester, 'editor_mod_add');
      await tapKey(tester, 'pedal_choice_$pitch');
      expect(control(pitch), findsOneWidget);
      await tapKey(tester, 'editor_control_$pitch');
      expect(text(tester, 'editor_feedback'), 'Random → Pitch');
      await turn(tester, 4);
      expect(storedOrZero(pitch), isNot(0));
      expect(
        find.descendant(
          of: find.byKey(const Key('editor_mod_source_random')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
    });
  });

  group('the encoder strip', () {
    Future<void> push(WidgetTester tester) => act(
      tester,
      () async => Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const ActivateIntent(),
      ),
    );

    testPage('a push after dragging the picture resets what the strip shows', (
      tester,
    ) async {
      await openEditor(tester);
      // A tile first, then the picture's point: the strip and the push
      // follow the point, not the tile that had focus.
      await tapKey(tester, 'editor_control_Oscillator1_Shape');
      final shape = stored('Oscillator1_Shape');
      final picture = find.byKey(const Key('editor_picture'));
      await act(
        tester,
        () => tester.dragFrom(tester.getCenter(picture), const Offset(-120, 0)),
      );
      final cutoff = rig.instruments
          .parametersOfDevice('Drift')
          .firstWhere((p) => p.name == 'Filter_Frequency');
      expect(stored(cutoff.name), isNot(cutoff.defaultValue));
      expect(text(tester, 'editor_feedback'), contains('Frequency'));
      await push(tester);
      expect(stored(cutoff.name), cutoff.defaultValue);
      expect(stored('Oscillator1_Shape'), shape);
    });

    testPage('a tile rebuilt by More settings keeps the encoder', (
      tester,
    ) async {
      await act(
        tester,
        () => rig.settings.chooseAbletonPreset(
          rig.stored.instruments.single.id,
          editorSound(
            'StringStudio',
            rig.instruments.parametersOfDevice('StringStudio'),
          ),
        ),
      );
      await openEditor(tester);
      await tapKey(tester, 'editor_tab_exciter');
      Map<String, State> states() => {
        for (final element in find.byType(EditorTile).evaluate())
          (element.widget as EditorTile).control.parameter:
              (element as StatefulElement).state,
      };
      // A tile that More settings moves into another row is built anew.
      final fewer = states();
      await tapKey(tester, 'editor_more');
      final more = states();
      final name = fewer.keys.firstWhere(
        (p) => more.containsKey(p) && !identical(more[p], fewer[p]),
      );
      await tapKey(tester, 'editor_control_$name');
      final label = text(tester, 'editor_feedback');
      await tapKey(tester, 'editor_more');
      expect(identical(states()[name], more[name]), isFalse);
      // A frame for the replaced tile's let-go.
      await tester.pump();
      expect(text(tester, 'editor_feedback'), label);
      final before = stored(name);
      await turn(tester, 2);
      expect(stored(name), isNot(before));
    });
  });

  group("Impulse's slots", () {
    testPage('a slot button shows that slot, and its settings edit that slot '
        'only', (tester) async {
      await openDevice(tester, 'InstrumentImpulse');
      await tapKey(tester, 'editor_tab_slots');
      expect(find.text('1 · C3'), findsOneWidget);
      expect(find.text('8 · C4'), findsOneWidget);
      expect(control('StartTune.0'), findsOneWidget);
      expect(control('StartTune.3'), findsNothing);
      await tapKey(tester, 'editor_slot_3');
      expect(control('StartTune.3'), findsOneWidget);
      expect(control('StartTune.0'), findsNothing);
      final before = storedOrZero('StartTune.0');
      final picked = storedOrZero('StartTune.3');
      await act(tester, (await drag(tester, 'StartTune.3')).up);
      expect(storedOrZero('StartTune.3'), isNot(picked));
      expect(storedOrZero('StartTune.0'), before);
      await tapKey(tester, 'editor_tab_global');
      expect(control('LinkVoices7and8'), findsOneWidget);
    });
  });
}
