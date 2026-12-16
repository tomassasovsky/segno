import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/view/device_editor_page.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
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
}
