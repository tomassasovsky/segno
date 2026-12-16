import 'dart:async';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/view/instrument_controls_dialog.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';

import '../helpers/instruments_control.dart';
import '../helpers/instruments_harness.dart';
import '../helpers/instruments_rig.dart';

/// An instrument's Pedals & controls (pen `J2uTq`) and the shared picker's
/// Instruments group, over the app's real control cubit.
void main() {
  late InstrumentsRig rig;
  late InstrumentsControl control;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    control = InstrumentsControl(rig);
    await control.load();
  });

  tearDown(() async {
    await control.close();
    await rig.dispose();
  });

  String keysId() => rig.settings.confirmed.instruments.first.id;

  void testPage(String description, Future<void> Function(WidgetTester) body) =>
      testWidgets(description, (tester) async {
        try {
          await act(tester, () => seedPenInstruments(rig));
          await pumpInstruments(tester, rig, control: control.cubit);
          await body(tester);
        } finally {
          await unmount(tester);
        }
      });

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('instruments_pedals')));
    await tester.pumpAndSettle();
  }

  testPage('opens empty, with the notes the buttons play, and closes', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('No shared assignments yet.'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('instruments_button_notes')),
        matching: find.text('C3'),
      ),
      findsOneWidget,
    );
    expect(
      tester.getRect(find.byKey(const Key('instruments_controls_sheet'))),
      const Rect.fromLTWH(360, 265, 1200, 551),
    );
    await tester.tap(find.byKey(const Key('instruments_controls_done')));
    await tester.pumpAndSettle();
    expect(find.byType(InstrumentControlsSheet), findsNothing);
  });

  testPage('the notes are edited in the mapping editor and saved', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('instruments_button_notes')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('instruments_mapping_learn')), findsNothing);
    await tester.tap(find.byKey(const Key('instruments_mapping_key_64')));
    await tester.pumpAndSettle();
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_mapping_keep'))),
    );
    expect(rig.stored.instruments.first.buttonNotes, [60, 64]);
    expect(find.byKey(const Key('instruments_mapping_editor')), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('instruments_button_notes')),
        matching: find.text('C3 E3'),
      ),
      findsOneWidget,
    );
  });

  testPage('Cancel keeps the notes as they were', (tester) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('instruments_button_notes')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('instruments_mapping_key_64')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('instruments_mapping_editor')), findsNothing);
    expect(rig.settings.confirmed.instruments.first.buttonNotes, [60]);
  });

  testPage('lists exactly the controls assigned to this instrument', (
    tester,
  ) async {
    final id = keysId();
    final other = rig.settings.confirmed.instruments.last.id;
    InstrumentNoteAction note(String instrument) => InstrumentNoteAction(
      instrument: instrument,
      notes: const [60, 67],
      hold: InstrumentHold.latch,
    );
    final sustain = InstrumentSustainAction(
      instrument: id,
      hold: InstrumentHold.held,
    );
    await act(tester, () async {
      await control.cubit.setPedalSetup(
        const PedalSetup()
            .withCustom(
              PedalButton.track1,
              bank: 1,
              pair: ControlGesturePair(press: note(id), hold: note(other)),
            )
            .copyWith(
              external: ExternalPedalSetup(
                jacks: {
                  PedalCtrlJack.ctrl1: ExternalJackSetup(
                    type: ExternalJackType.dualSwitch,
                    // Kept for a single switch, which is not plugged in.
                    single: ExternalSwitchSetup(
                      gestures: ControlGesturePair(press: note(id)),
                    ),
                    dualFirst: ExternalSwitchSetup(
                      gestures: ControlGesturePair(press: note(other)),
                    ),
                    dualSecond: ExternalSwitchSetup(
                      hardware: ExternalSwitchHardware.latching,
                      gestures: ControlGesturePair(press: note(id)),
                      change: sustain,
                    ),
                  ),
                  PedalCtrlJack.ctrl2: ExternalJackSetup(
                    type: ExternalJackType.expression,
                    expression: ExternalExpressionSetup(
                      mappings: [
                        ExpressionMapping(
                          target: InstrumentLevelTarget(id),
                          heel: 0,
                          toe: 1,
                        ),
                        ExpressionMapping(
                          target: InstrumentParamTarget(
                            id,
                            rig.instruments.parametersOf('keys').first.key,
                          ),
                        ),
                        ExpressionMapping(
                          target: InstrumentLevelTarget(other),
                          heel: 0,
                          toe: 1,
                        ),
                      ],
                    ),
                  ),
                },
              ),
            ),
      );
      rig.connectDevice('usb', 'USB pads');
      await control.addMapping(
        MidiMapping(
          id: 'draft',
          source: MidiSource(
            device: 'usb',
            kind: ControllerSourceKind.midiNote,
            number: 36,
            channel: 9,
          ),
          behavior: MidiBehavior.momentary,
          controls: [
            MidiActionControl(key: sustain.key),
            MidiActionControl(key: note(other).key),
          ],
        ),
      );
    });
    await open(tester);
    final texts = tester
        .widgetList<PanelText>(
          find.descendant(
            of: find.byKey(const Key('instruments_assignments')),
            matching: find.byType(PanelText),
          ),
        )
        .map((text) => text.text)
        .toList();
    expect(texts, [
      'Track 5 · Press',
      'C3 G3 · Latch',
      'CTRL 1 · Button 2 · On change',
      'Sustain · While held',
      'CTRL 2 · Expression',
      'Volume',
      'CTRL 2 · Expression',
      'Brightness',
      'Note 36 · Ch 10',
      'Sustain · While held',
    ]);
  });

  testPage('an instrument removed under the sheet leaves its notes fixed', (
    tester,
  ) async {
    await open(tester);
    await act(tester, () async => unawaited(rig.settings.remove(keysId())));
    expect(
      tester
          .widget<PanelButton>(
            find.byKey(const Key('instruments_button_notes')),
          )
          .onTap,
      isNull,
    );
  });

  testPage('the shared picker offers each instrument its notes and sustain', (
    tester,
  ) async {
    final id = keysId();
    final chosen = Completer<ControlAction?>();
    final context = tester.element(find.byKey(const Key('instruments_pedals')));
    unawaited(
      showControlActionPicker(
        context,
        title: 'Press',
        current: null,
        trackNames: const [],
      ).then((choice) => chosen.complete(choice?.value)),
    );
    await tester.pumpAndSettle();
    final tab = find.byKey(const Key('pedal_choice_group_instruments'));
    // The last tab of a strip that scrolls sideways.
    await tester.scrollUntilVisible(
      tab,
      300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('pedal_choice_picker')),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.right,
            ),
          )
          .first,
    );
    await tester.tap(tab);
    await tester.pumpAndSettle();
    expect(find.text('Electric keys · C3 · While held'), findsOneWidget);
    expect(find.text('Acoustic kit · Sustain · Latch'), findsOneWidget);
    await tester.tap(
      find.byKey(Key('pedal_choice_instrument:$id:notes:60:latch')),
    );
    await tester.pumpAndSettle();
    expect(
      await chosen.future,
      InstrumentNoteAction(
        instrument: id,
        notes: const [60],
        hold: InstrumentHold.latch,
      ),
    );
  });
}
