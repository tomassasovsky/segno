import 'dart:async';

import 'package:controller_repository/controller_repository.dart'
    show ControllerSourceKind, RawControllerInput;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_page.dart';
import 'package:segno/notices/notices.dart';

import '../../helpers/notice_log.dart';
import '../helpers/instruments_harness.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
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

  String keysId() => rig.settings.confirmed.instruments.first.id;

  /// Opens Played by, then the [played] source's editor there.
  Future<void> openRow(WidgetTester tester, String played) async {
    await tester.tap(find.byKey(const Key('instruments_played_by_midi')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        Key(
          played == 'midi'
              ? 'instruments_midi_device'
              : 'instruments_keys_mappings',
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  Future<void> done(WidgetTester tester) => act(tester, () async {
    await tester.tap(find.byKey(const Key('instruments_editor_done')));
  });

  Finder step(String stepper, {required bool up}) => find.descendant(
    of: find.byKey(Key(stepper)),
    matching: find.byKey(Key(up ? 'panel_step_up' : 'panel_step_down')),
  );

  bool stepOn(WidgetTester tester, String stepper, {required bool up}) =>
      tester.widget<PanelButton>(step(stepper, up: up)).onTap != null;

  Future<void> tapStep(
    WidgetTester tester,
    String stepper, {
    required bool up,
  }) async {
    await tester.tap(step(stepper, up: up));
    await tester.pumpAndSettle();
  }

  Finder fieldText(String field, String text) =>
      find.descendant(of: find.byKey(Key(field)), matching: find.text(text));

  Future<void> type(WidgetTester tester, String field, String digits) async {
    await tap(tester, field);
    for (final digit in digits.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey(0x30 + int.parse(digit)));
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
  }

  group('MIDI input', () {
    testPage('opens from Played by and saves the device, channel and range '
        'on Done', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      rig.connectDevice('MIDI In', 'MIDI In');
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('instruments_midi_input_sheet')), findsOne);
      // The sheet's title over Played by's MIDI input block.
      expect(find.text('MIDI input'), findsNWidgets(2));
      expect(
        find.text(
          'Incoming pitch and velocity pass through the full selected range.',
        ),
        findsOneWidget,
      );
      await tap(tester, 'instruments_midi_port_MIDI In');
      // The channel field takes encoder entry: press, turn, press.
      await tap(tester, 'instruments_midi_channel');
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      // The highest note takes typed digits, kept within MIDI.
      await tap(tester, 'instruments_midi_high');
      for (final key in [
        LogicalKeyboardKey.digit9,
        LogicalKeyboardKey.digit6,
      ]) {
        await tester.sendKeyEvent(key);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(rig.stored.byId(keysId())!.midi.deviceId, 'USB controller');
      await done(tester);
      expect(
        find.byKey(const Key('instruments_midi_input_sheet')),
        findsNothing,
      );
      final midi = rig.stored.byId(keysId())!.midi;
      expect(midi.deviceId, 'MIDI In');
      expect(midi.channel, 4);
      expect(midi.high, 96);
      expect(midi.enabled, isTrue);
    });

    testPage('Cancel saves nothing, nested edits included', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      await tap(tester, 'instruments_midi_remapping');
      expect(find.text('MIDI note mappings'), findsOneWidget);
      expect(find.text('No custom mappings.'), findsOneWidget);
      await tap(tester, 'instruments_mapping_add');
      expect(find.text('Add MIDI mapping'), findsOneWidget);
      await tap(tester, 'instruments_mapping_learn');
      expect(find.text('Waiting for MIDI'), findsOneWidget);
      await act(
        tester,
        () => rig.sendMidi(
          'USB controller',
          const RawControllerInput(
            kind: ControllerSourceKind.midiNote,
            id: 36,
            value: 90,
          ),
        ),
      );
      expect(find.text('MIDI C1'), findsOneWidget);
      expect(find.text('USB controller · Channel 1'), findsOneWidget);
      await tap(tester, 'instruments_mapping_key_62');
      await tap(tester, 'instruments_mapping_keep');
      expect(find.byKey(const Key('instruments_mapping_row_0')), findsOne);
      await tap(tester, 'instruments_editor_done');
      expect(find.byKey(const Key('instruments_midi_input_sheet')), findsOne);
      // Back closes the sheet; the remap never reaches the store.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('instruments_midi_input_sheet')),
        findsNothing,
      );
      expect(rig.stored.byId(keysId())!.midi.remaps, isEmpty);
    });

    testPage('minus and plus step the channel and the range, off at their '
        'limits, and Done saves them', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      const channel = 'instruments_midi_channel_stepper';
      const low = 'instruments_midi_low_stepper';
      const high = 'instruments_midi_high_stepper';
      // Channel 1 steps down to All, its floor.
      await tapStep(tester, channel, up: false);
      expect(fieldText('instruments_midi_channel', 'All channels'), findsOne);
      expect(stepOn(tester, channel, up: false), isFalse);
      await tapStep(tester, channel, up: true);
      await tapStep(tester, channel, up: true);
      expect(fieldText('instruments_midi_channel', '2'), findsOne);
      // The full range sits at both ends of MIDI.
      expect(stepOn(tester, low, up: false), isFalse);
      expect(stepOn(tester, high, up: true), isFalse);
      await tapStep(tester, low, up: true);
      await tapStep(tester, high, up: false);
      expect(fieldText('instruments_midi_low', '1'), findsOne);
      expect(fieldText('instruments_midi_high', '126'), findsOne);
      expect(stepOn(tester, low, up: false), isTrue);
      expect(stepOn(tester, high, up: true), isTrue);
      expect(rig.stored.byId(keysId())!.midi.channel, 1);
      await done(tester);
      final midi = rig.stored.byId(keysId())!.midi;
      expect(midi.channel, 2);
      expect(midi.low, 1);
      expect(midi.high, 126);
    });

    testPage('the channel steps up to 16 and stops', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      const channel = 'instruments_midi_channel_stepper';
      await type(tester, 'instruments_midi_channel', '15');
      expect(stepOn(tester, channel, up: true), isTrue);
      await tapStep(tester, channel, up: true);
      expect(fieldText('instruments_midi_channel', '16'), findsOne);
      expect(stepOn(tester, channel, up: true), isFalse);
    });

    testPage('the range steppers keep the lowest note at or below the '
        'highest, and Cancel drops them', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      const low = 'instruments_midi_low_stepper';
      const high = 'instruments_midi_high_stepper';
      await type(tester, 'instruments_midi_low', '60');
      await type(tester, 'instruments_midi_high', '61');
      await tapStep(tester, low, up: true);
      expect(fieldText('instruments_midi_low', '61'), findsOne);
      // Lowest meets highest: neither can pass the other.
      expect(stepOn(tester, low, up: true), isFalse);
      expect(stepOn(tester, high, up: false), isFalse);
      await tapStep(tester, high, up: true);
      expect(stepOn(tester, low, up: true), isTrue);
      await tapStep(tester, low, up: false);
      expect(fieldText('instruments_midi_low', '60'), findsOne);
      expect(fieldText('instruments_midi_high', '62'), findsOne);
      await tester.tap(find.byKey(const Key('instruments_editor_cancel')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('instruments_midi_input_sheet')),
        findsNothing,
      );
      final midi = rig.stored.byId(keysId())!.midi;
      expect(midi.channel, 1);
      expect(midi.low, 0);
      expect(midi.high, 127);
    });

    testPage('a step replaces an open draft', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      // A tap on the field opens a draft; the encoder moves it to 3.
      await tap(tester, 'instruments_midi_low');
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      }
      await tester.pump();
      expect(fieldText('instruments_midi_low', '3'), findsOne);
      await tapStep(tester, 'instruments_midi_low_stepper', up: true);
      expect(fieldText('instruments_midi_low', '1'), findsOne);
      // The next press opens a draft of the stepped value.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await done(tester);
      expect(rig.stored.byId(keysId())!.midi.low, 1);
    });

    testPage("minus and plus step the mapping editor's note number", (
      tester,
    ) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      await tap(tester, 'instruments_midi_remapping');
      await tap(tester, 'instruments_mapping_add');
      const entry = 'instruments_mapping_entry_stepper';
      await tapStep(tester, entry, up: true);
      expect(fieldText('instruments_mapping_entry', '61'), findsOne);
      await tapStep(tester, entry, up: false);
      await tapStep(tester, entry, up: false);
      expect(fieldText('instruments_mapping_entry', '59'), findsOne);
      await tap(tester, 'instruments_mapping_add_note');
      expect(find.byKey(const Key('instruments_mapping_chip_59')), findsOne);
      await type(tester, 'instruments_mapping_entry', '127');
      expect(stepOn(tester, entry, up: true), isFalse);
      await type(tester, 'instruments_mapping_entry', '0');
      expect(stepOn(tester, entry, up: false), isFalse);
    });

    testPage('Back on a nested page goes back one page', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      await tap(tester, 'instruments_midi_remapping');
      await tap(tester, 'instruments_mapping_add');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('MIDI note mappings'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('MIDI input'), findsNWidgets(2));
    });
  });

  group('computer keys', () {
    testPage('the list shows the 13 default rows; Learn takes the next key '
        'and Done saves', (tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'keys');
      await tester.pumpAndSettle();
      expect(find.text('Computer key mappings'), findsOneWidget);
      final rows = rig.stored.byId(keysId())!.keys.mappings;
      expect(rows, hasLength(13));
      await tap(tester, 'instruments_mapping_edit_0');
      expect(find.text('Edit computer key mapping'), findsOneWidget);
      expect(find.text('View C3–C5'), findsOneWidget);
      await tap(tester, 'instruments_mapping_learn');
      expect(find.text('Press a key'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        find.text('Choose a letter, number or punctuation key.'),
        findsOneWidget,
      );
      // A mapped key conflicts; Use mapping waits for another.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
      await tester.pump();
      expect(
        find.text(
          'This source already has a mapping. Edit its existing notes.',
        ),
        findsOneWidget,
      );
      await tap(tester, 'instruments_mapping_learn');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.pump();
      await tap(tester, 'instruments_mapping_view_up');
      expect(find.text('View C4–C6'), findsOneWidget);
      await tap(tester, 'instruments_mapping_key_76');
      await tap(tester, 'instruments_mapping_keep');
      await done(tester);
      final saved = rig.stored.byId(keysId())!.keys;
      expect(saved.enabled, isTrue);
      expect(saved.mappings.first, const KeyMapping(key: 'Z', notes: [60, 76]));
    });

    testPage('a key held when Learn starts still ends when released', (
      tester,
    ) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig, computerKeys: true);
      await openRow(tester, 'keys');
      await tester.pumpAndSettle();
      await tap(tester, 'instruments_mapping_edit_0');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
      expect(rig.instruments.notes.keysDown, ['S']);
      await tap(tester, 'instruments_mapping_learn');
      expect(find.text('Press a key'), findsOneWidget);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
      expect(rig.instruments.notes.keysDown, isEmpty);
      expect(find.text('Press a key'), findsOneWidget, reason: 'still waits');
      // The next key down is learned and plays nothing.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyL);
      expect(rig.instruments.notes.keysDown, isEmpty);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyL);
      await tester.pump();
      expect(find.text('L'), findsOneWidget);
    });

    testPage('the appliance has no computer keys, and MIDI input still opens', (
      tester,
    ) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig, appliance: true);
      expect(find.byKey(const Key('instruments_played_by_keys')), findsNothing);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      expect(find.text('MIDI input'), findsWidgets);
    });
  });

  testPage('while Done saves, neither Back nor the barrier closes the sheet', (
    tester,
  ) async {
    await act(tester, () => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await openRow(tester, 'midi');
    await tester.pumpAndSettle();
    rig.store.gate = Completer<void>();
    await tap(tester, 'instruments_midi_channel');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await done(tester);
    // The sheet takes no taps while it saves.
    await tester.tap(
      find.byKey(const Key('instruments_midi_remapping')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.text('MIDI note mappings'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tapAt(const Offset(20, 1060));
    await tester.pump();
    expect(find.byKey(const Key('instruments_midi_input_sheet')), findsOne);
    final cancel = tester.widget<PanelButton>(
      find.byKey(const Key('instruments_editor_cancel')),
    );
    expect(cancel.onTap, isNull);
    await act(tester, () async => rig.store.gate!.complete());
    expect(find.byKey(const Key('instruments_midi_input_sheet')), findsNothing);
    expect(rig.stored.byId(keysId())!.midi.channel, 2);
  });

  testPage('a change made elsewhere closes the sheet and says so', (
    tester,
  ) async {
    await act(tester, () => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    final said = NoticeLog(
      tester.element(find.byType(AudioRoutingPage)).read<NoticesCubit>(),
    );
    addTearDown(said.close);
    await openRow(tester, 'keys');
    await tester.pumpAndSettle();
    await act(
      tester,
      () => rig.settings.setComputerKeys(
        keysId(),
        const ComputerKeys(
          enabled: true,
          mappings: [
            KeyMapping(key: 'Q', notes: [50]),
          ],
        ),
      ),
    );
    expect(find.byKey(const Key('instruments_mapping_list')), findsNothing);
    expect(
      said.titles.single,
      'This instrument changed elsewhere, so its editor closed without '
      'saving.',
    );
  });

  testPage('the feedback line shows a sustain pedal the engine holds', (
    tester,
  ) async {
    await act(tester, () => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    final slot = rig.settings.confirmed.instruments.first.slot;
    await act(tester, () async {
      rig.engine.instrumentSustain(slot: slot, origin: 0x8000, on: true);
      await rig.tick();
    });
    expect(
      find.descendant(
        of: find.byKey(const Key('instruments_activity')),
        matching: find.text('Sustain held'),
      ),
      findsOneWidget,
    );
    await act(tester, () async {
      rig.engine.instrumentSustain(slot: slot, origin: 0x8000, on: false);
      await rig.tick();
    });
    expect(
      find.descendant(
        of: find.byKey(const Key('instruments_activity')),
        matching: find.text('Sustain held'),
      ),
      findsNothing,
    );
  });
}
