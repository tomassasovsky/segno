import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/view/device_editor_page.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/operator_editor_layout.dart';
import 'package:segno/instruments/view/operator_wave_panel.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno_engine/segno_engine.dart' show InstrumentDevice;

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

  Future<void> tapKey(WidgetTester tester, String key) =>
      act(tester, () => tester.tap(find.byKey(Key(key))));

  // The editor's Back is the top one: the page under it has its own.
  Future<void> tapBack(WidgetTester tester) => act(
    tester,
    () => tester.tap(find.byKey(const Key('loop_settings_back')).last),
  );

  double stored(String name) =>
      (rig.stored.instruments.single.sound as AbletonSound).values[name]!;

  Finder control(String parameter) =>
      find.byKey(Key('editor_control_$parameter'));

  Future<void> openEditor(WidgetTester tester) async {
    await pumpInstruments(tester, rig);
    await tapKey(tester, 'instruments_edit_sound');
    expect(find.byType(DeviceEditorPage), findsOneWidget);
  }

  testPage('Edit sound opens the editor on the preset; Back returns', (
    tester,
  ) async {
    await openEditor(tester);
    expect(text(tester, 'loop_settings_title'), 'Glass Sub');
    expect(text(tester, 'editor_subtitle'), 'Drift · Synth bass');
    expect(find.text('SETTINGS / Instruments'), findsOneWidget);
    for (final tab in [
      'Oscillators',
      'Mixer',
      'Filter',
      'Envelopes',
      'LFO',
      'Mod matrix',
      'Voice',
    ]) {
      expect(find.text(tab), findsOneWidget);
    }
    expect(control('Oscillator1_Type'), findsOneWidget);
    expect(text(tester, 'editor_feedback'), 'Saved');
    // Why it may be silent comes first, as on the Instruments page.
    expect(text(tester, 'editor_reasons'), 'No controller assigned');
    await tapBack(tester);
    expect(find.byType(DeviceEditorPage), findsNothing);
    expect(find.byKey(const Key('instruments_edit_sound')), findsOneWidget);
  });

  testPage('a slider is heard while it moves and saved when let go', (
    tester,
  ) async {
    await openEditor(tester);
    final before = stored('Oscillator1_Shape');
    final slider = find.descendant(
      of: control('Oscillator1_Shape'),
      matching: find.byType(LoopSlider),
    );
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();
    expect(text(tester, 'editor_feedback'), 'Changing Shape · heard now');
    expect(rig.instruments.state.deviceDrafts, isNotEmpty);
    expect(stored('Oscillator1_Shape'), before);
    await act(tester, gesture.up);
    expect(text(tester, 'editor_feedback'), 'Saved');
    expect(stored('Oscillator1_Shape'), greaterThan(before));
    expect(rig.instruments.state.deviceDrafts, isEmpty);
  });

  testPage('a double tap saves the default of the parameter', (tester) async {
    await openEditor(tester);
    final parameter = rig.instruments
        .parametersOfDevice('Drift')
        .firstWhere((p) => p.name == 'Oscillator1_Shape');
    expect(parameter.defaultValue, greaterThan(parameter.min));
    expect(stored(parameter.name), isNot(parameter.defaultValue));
    final slider = find.descendant(
      of: control(parameter.name),
      matching: find.byType(LoopSlider),
    );
    final rail = tester.getRect(slider);
    final at = rail.centerLeft + Offset(rail.width * 0.1, 0);
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 100));
    await act(tester, () => tester.tapAt(at));
    expect(stored(parameter.name), parameter.defaultValue);
    expect(
      tester.widget<LoopSlider>(slider).value,
      closeTo(
        (parameter.defaultValue - parameter.min) /
            (parameter.max - parameter.min),
        1e-9,
      ),
    );
    expect(text(tester, 'editor_feedback'), 'Saved');
    expect(rig.instruments.state.deviceDrafts, isEmpty);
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
    await act(
      tester,
      () => tester.tap(
        find.descendant(
          of: control('Lfo_Retrigger'),
          matching: find.byType(PanelButton),
        ),
      ),
    );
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
    await act(
      tester,
      () => tester.tap(
        find.descendant(
          of: control('Oscillator1_Transpose'),
          matching: find.byKey(const Key('editor_step_up')),
        ),
      ),
    );
    expect(stored('Oscillator1_Transpose'), octave + 1);
  });

  testPage('the keyboard shows on demand, remembered on the way back', (
    tester,
  ) async {
    await openEditor(tester);
    expect(find.byType(InstrumentKeyboard), findsNothing);
    await tapKey(tester, 'editor_keyboard');
    expect(find.byType(InstrumentKeyboard), findsOneWidget);
    expect(rig.settings.editorKeyboard, isTrue);
    await tapBack(tester);
    await tapKey(tester, 'instruments_edit_sound');
    expect(find.byType(InstrumentKeyboard), findsOneWidget);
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

  testPage('a slider dragged when its tab or rate mode changes is dropped', (
    tester,
  ) async {
    await openEditor(tester);
    final before = stored('Oscillator1_Shape');
    Future<TestGesture> drag(String parameter) async {
      final gesture = await tester.startGesture(
        tester.getCenter(
          find.descendant(
            of: control(parameter),
            matching: find.byType(LoopSlider),
          ),
        ),
      );
      await gesture.moveBy(const Offset(80, 0));
      await tester.pump();
      return gesture;
    }

    final shape = await drag('Oscillator1_Shape');
    expect(rig.instruments.state.deviceDrafts, isNotEmpty);
    await tapKey(tester, 'editor_tab_mixer');
    expect(rig.instruments.state.deviceDrafts, isEmpty);
    expect(text(tester, 'editor_feedback'), 'Saved');
    await act(tester, shape.up);
    expect(stored('Oscillator1_Shape'), before);

    await tapKey(tester, 'editor_tab_lfo');
    final time = stored('Lfo_Time');
    final rate = await drag('Lfo_Time');
    await tapKey(tester, 'editor_option_Lfo_Mode_0');
    await act(tester, rate.up);
    expect(stored('Lfo_Mode'), 0);
    expect(stored('Lfo_Time'), time);
    expect(rig.instruments.state.deviceDrafts, isEmpty);

    // A control the new mode keeps goes on moving, and is saved when let go.
    final amount = stored('Lfo_Amount');
    final kept = await drag('Lfo_Amount');
    await tapKey(tester, 'editor_option_Lfo_Mode_2');
    expect(stored('Lfo_Mode'), 2);
    await kept.moveBy(const Offset(10, 0));
    await tester.pump();
    expect(text(tester, 'editor_feedback'), 'Changing Amount · heard now');
    await act(tester, kept.up);
    expect(stored('Lfo_Amount'), isNot(amount));
    expect(rig.instruments.state.deviceDrafts, isEmpty);
  });

  testPage('steppers read as decrease and increase', (tester) async {
    final semantics = tester.ensureSemantics();
    await openEditor(tester);
    await tapKey(tester, 'editor_tab_voice');
    for (final label in [
      'Transpose, Decrease',
      'Transpose, Increase',
      'Pitch bend range, Decrease',
      'Pitch bend range, Increase',
    ]) {
      expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
    }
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
    expect(text(tester, 'loop_settings_title'), 'Soft Tines');
    expect(text(tester, 'editor_subtitle'), 'Electric · Synth bass');
    expect(control('MalletStiffness'), findsOneWidget);

    await tapKey(tester, 'editor_tab_damperPickup');
    await tapKey(tester, 'editor_option_PickupModel_0');
    expect(stored('PickupModel'), 0);
    await tapKey(tester, 'editor_option_PickupModel_1');
    expect(stored('PickupModel'), 1);

    await tapKey(tester, 'editor_tab_voice');
    expect(find.text('0 st'), findsOneWidget);
    await tapKey(tester, 'editor_step_up');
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
    expect(control('ExcitatorStiffnessKbdMod'), findsNothing);
    expect(control('GeoExcitatorAbsolute'), findsNothing);

    await tapKey(tester, 'editor_more');
    expect(find.text('Fewer settings'), findsOneWidget);
    expect(find.text('Exciter by key'), findsOneWidget);
    expect(control('ExcitatorStiffnessKbdMod'), findsOneWidget);
    final fixed = stored('GeoExcitatorAbsolute');
    await act(
      tester,
      () => tester.tap(
        find.descendant(
          of: control('GeoExcitatorAbsolute'),
          matching: find.byType(PanelButton),
        ),
      ),
    );
    expect(stored('GeoExcitatorAbsolute'), 1 - fixed);

    // The body has nothing more; the tab after it is still open.
    await tapKey(tester, 'editor_tab_body');
    expect(find.byKey(const Key('editor_more')), findsNothing);
    await tapKey(tester, 'editor_tab_filter');
    expect(control('FilterQFactorEnvMod'), findsOneWidget);

    // A slider dragged when Fewer settings hides it is dropped.
    final before = stored('FilterQFactorEnvMod');
    final slider = find.descendant(
      of: control('FilterQFactorEnvMod'),
      matching: find.byType(LoopSlider),
    );
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(80, 0));
    await tester.pump();
    expect(find.textContaining('heard now'), findsOneWidget);
    await tapKey(tester, 'editor_more');
    await drag.up();
    await tester.pump();
    expect(find.textContaining('heard now'), findsNothing);
    expect(control('FilterQFactorEnvMod'), findsNothing);
    expect(stored('FilterQFactorEnvMod'), before);
  });

  testPage('More settings scrolls by touch and follows the encoder', (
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
    final panel = tester.getRect(find.byType(SingleChildScrollView).last);
    bool visible(Rect rect) =>
        rect.top >= panel.top - 1 && rect.bottom <= panel.bottom + 1;
    Rect last() => tester.getRect(control('GeoDamperVelModulation'));
    expect(visible(last()), isFalse);

    // A drag up that starts on a slider scrolls and leaves its value.
    final decay = stored('StringDecay');
    await tester.drag(
      find.descendant(
        of: control('StringDecay'),
        matching: find.byType(LoopSlider),
      ),
      const Offset(0, -400),
    );
    await tester.pumpAndSettle();
    expect(visible(last()), isTrue);
    expect(stored('StringDecay'), decay);
    await tapKey(tester, 'editor_tab_filter');
    await tapKey(tester, 'editor_tab_string');

    // The encoder steps through the controls, each in sight when focused.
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

  Future<void> openDevice(WidgetTester tester, String device) async {
    await act(
      tester,
      () => rig.settings.chooseAbletonPreset(
        rig.stored.instruments.single.id,
        editorSound(device, rig.instruments.parametersOfDevice(device)),
      ),
    );
    await openEditor(tester);
  }

  double storedOrZero(String name) =>
      (rig.stored.instruments.single.sound as AbletonSound).values[name] ?? 0;

  group('the drawn wave', () {
    Finder bars() => find.descendant(
      of: find.byType(OperatorWavePanel),
      matching: find.byWidgetPredicate(
        (w) => w is CustomPaint && w.size == Size.infinite,
      ),
    );

    /// The middle of bar [k] of [of], at [level].
    Offset at(WidgetTester tester, int k, double level, {int of = 32}) {
      final rect = tester.getRect(bars());
      return Offset(
        rect.left + rect.width * (k + 0.5) / of,
        rect.bottom - rect.height * level,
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
      expect(text(tester, 'editor_wave_harmonic'), 'Harmonic 9');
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
      await tapKey(tester, 'editor_wave_undo');
      expect(levels(0), before);
    });

    testPage('Level sets the harmonic touched last, and is undone too', (
      tester,
    ) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      await act(tester, () => tester.tapAt(at(tester, 10, 0.5)));
      final name = operatorHarmonic(0, 10);
      expect(storedOrZero(name), closeTo(0.5, 0.02));
      await act(
        tester,
        () => tester.drag(
          find.descendant(of: control(name), matching: find.byType(LoopSlider)),
          const Offset(60, 0),
        ),
      );
      expect(storedOrZero(name), isNot(closeTo(0.5, 0.02)));
      await tapKey(tester, 'editor_wave_undo');
      expect(storedOrZero(name), closeTo(0.5, 0.02));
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

    testPage('the encoder chooses a harmonic', (tester) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      Focus.of(tester.element(bars())).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      }
      await tester.pump();
      expect(text(tester, 'editor_wave_harmonic'), 'Harmonic 4');
      expect(control(operatorHarmonic(0, 3)), findsOneWidget);
      // Pressed again, a turn moves on to the next control.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(text(tester, 'editor_wave_harmonic'), 'Harmonic 4');
    });

    testPage('fewer harmonics keep the chosen one among them', (tester) async {
      await openDevice(tester, 'Operator');
      await tapKey(tester, 'editor_tab_drawnWave');
      await act(tester, () => tester.tapAt(at(tester, 30, 0.5)));
      await act(tester, () => tester.tap(find.text('16')));
      expect(text(tester, 'editor_wave_harmonic'), 'Harmonic 16');
      await act(tester, () => tester.tapAt(at(tester, 15, 0.7, of: 16)));
      expect(levels(0)[15], closeTo(0.7, 0.02));
      expect(levels(0)[30], closeTo(0.5, 0.02));
    });
  });

  group("Meld's modulation", () {
    testPage('opens on every amount in use, by its source', (tester) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      expect(find.text('In use · 11'), findsOneWidget);
      expect(control(meldAmount('modEnvA', 'filterFrequency')), findsOneWidget);
      // A sixth amount of a source goes on in a row of its own.
      expect(control(meldAmount('lfo1A', 'lfo2Rate')), findsOneWidget);
      expect(control(meldAmount('lfo1A', 'volume')), findsNothing);
      await tapKey(tester, 'editor_mod_page_engineB');
      expect(find.text('In use · 0'), findsOneWidget);
      expect(find.textContaining('Nothing is modulated here'), findsOneWidget);
    });

    testPage('an amount set to zero stays until the view changes', (
      tester,
    ) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      final pan = meldAmount('lfo1A', 'pan');
      final slider = find.descendant(
        of: control(pan),
        matching: find.byType(LoopSlider),
      );
      await tester.tap(slider);
      await tester.pump(const Duration(milliseconds: 60));
      await act(tester, () => tester.tap(slider));
      await tester.pump(const Duration(milliseconds: 400));
      expect(storedOrZero(pan), 0);
      expect(find.text('In use · 10'), findsOneWidget);
      expect(control(pan), findsOneWidget);
      await tapKey(tester, 'editor_mod_in_use');
      expect(control(pan), findsNothing);
    });

    testPage("a source's name opens it, and an amount is added there", (
      tester,
    ) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      await tapKey(tester, 'editor_row_lfo1A');
      expect(find.text('LFO 1 A · 6'), findsOneWidget);
      final volume = meldAmount('lfo1A', 'volume');
      await act(
        tester,
        () => tester.drag(
          find.descendant(
            of: control(volume),
            matching: find.byType(LoopSlider),
          ),
          const Offset(60, 0),
        ),
      );
      expect(storedOrZero(volume), isNot(0));
      expect(find.text('LFO 1 A · 7'), findsOneWidget);
      await tapKey(tester, 'editor_mod_in_use');
      expect(control(volume), findsOneWidget);
    });

    testPage('the source list puts those in use first, without MPE', (
      tester,
    ) async {
      await openDevice(tester, 'InstrumentMeld');
      await tapKey(tester, 'editor_tab_modulation');
      await tapKey(tester, 'editor_mod_source');
      expect(find.text('Mod env A · 2'), findsOneWidget);
      expect(find.text('Note bend'), findsNothing);
      expect(find.text('Slide'), findsNothing);
      await act(tester, () => tester.tap(find.text('Random')));
      expect(find.text('Random · 0'), findsOneWidget);
      expect(control(meldAmount('random', 'pitch')), findsOneWidget);
    });
  });

  group("Impulse's slots", () {
    testPage('opens on the first slot; a slot button shows that slot, and '
        'its settings edit that slot only', (tester) async {
      await openDevice(tester, 'InstrumentImpulse');
      expect(find.text('1 · C3'), findsOneWidget);
      expect(find.text('8 · C4'), findsOneWidget);
      expect(control('StartTune.0'), findsOneWidget);
      expect(control('StartTune.3'), findsNothing);
      await tapKey(tester, 'editor_slot_3');
      expect(control('StartTune.3'), findsOneWidget);
      expect(control('StartTune.0'), findsNothing);
      final before = storedOrZero('StartTune.0');
      final picked = storedOrZero('StartTune.3');
      await act(
        tester,
        () => tester.drag(
          find.descendant(
            of: control('StartTune.3'),
            matching: find.byType(LoopSlider),
          ),
          const Offset(60, 0),
        ),
      );
      expect(storedOrZero('StartTune.3'), isNot(picked));
      expect(storedOrZero('StartTune.0'), before);
      await tapKey(tester, 'editor_tab_global');
      expect(control('LinkVoices7and8'), findsOneWidget);
    });
  });
}
