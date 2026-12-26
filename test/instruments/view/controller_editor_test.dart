import 'dart:async';

import 'package:controller_repository/controller_repository.dart'
    show ControllerSourceKind, RawControllerInput;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/instruments/view/instruments_page.dart';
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
    matching: find.byKey(Key(up ? 'step_up' : 'step_down')),
  );

  bool stepOn(WidgetTester tester, String stepper, {required bool up}) =>
      tester
          .widget<BoardTappable>(
            find.descendant(
              of: step(stepper, up: up),
              matching: find.byType(BoardTappable),
            ),
          )
          .onTap !=
      null;

  Future<void> tapStep(
    WidgetTester tester,
    String stepper, {
    required bool up,
  }) async {
    await tester.tap(step(stepper, up: up));
    await tester.pumpAndSettle();
  }

  Finder shows(String part, String text) =>
      find.descendant(of: find.byKey(Key(part)), matching: find.text(text));

  /// Whether the encoder's focus is on a control of [page].
  bool focusIn(String page) => find
      .descendant(
        of: find.byKey(Key(page)),
        matching: find.byElementPredicate(
          (e) => e == FocusManager.instance.primaryFocus?.context,
        ),
      )
      .evaluate()
      .isNotEmpty;

  const popup = Key('instruments_popup');
  const midiPage = Key('instruments_midi_input_sheet');
  const channel = 'instruments_midi_channel';
  const low = 'instruments_midi_low';
  const high = 'instruments_midi_high';

  group('MIDI input', () {
    Future<void> openMidi(WidgetTester tester) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
    }

    testPage('opens from Played by and saves the device, channel and range '
        'on Done', (tester) async {
      rig.connectDevice('MIDI In', 'MIDI In');
      await openMidi(tester);
      expect(find.byKey(midiPage), findsOne);
      // The popup's title over Played by's MIDI input block.
      expect(find.text('MIDI input'), findsNWidgets(2));
      await tap(tester, 'instruments_midi_port_MIDI In');
      // Channel 1 steps down to All, its floor.
      await tapStep(tester, channel, up: false);
      expect(shows(channel, 'All'), findsOne);
      expect(stepOn(tester, channel, up: false), isFalse);
      await tapStep(tester, channel, up: true);
      await tapStep(tester, channel, up: true);
      expect(shows(channel, '2'), findsOne);
      // The full range sits at both ends of MIDI.
      expect(stepOn(tester, low, up: false), isFalse);
      expect(stepOn(tester, high, up: true), isFalse);
      await tapStep(tester, low, up: true);
      await tapStep(tester, high, up: false);
      expect(shows(low, 'C♯-2'), findsOne);
      expect(shows(high, 'F♯8'), findsOne);
      expect(rig.stored.byId(keysId())!.midi.deviceId, 'USB controller');
      await done(tester);
      expect(find.byKey(popup), findsNothing);
      final midi = rig.stored.byId(keysId())!.midi;
      expect(midi.deviceId, 'MIDI In');
      expect(midi.channel, 2);
      expect((midi.low, midi.high), (1, 126));
      expect(midi.enabled, isTrue);
    });

    testPage('holding a stepper repeats, up to its limit', (tester) async {
      await openMidi(tester);
      final hold = await tester.startGesture(
        tester.getCenter(step(channel, up: true)),
      );
      await tester.pump(const Duration(milliseconds: 390));
      expect(shows(channel, '1'), findsOne);
      await tester.pump(const Duration(milliseconds: 20));
      expect(shows(channel, '2'), findsOne);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(shows(channel, '7'), findsOne);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(shows(channel, '16'), findsOne);
      await hold.up();
      await tester.pumpAndSettle();
      expect(stepOn(tester, channel, up: true), isFalse);
      // The hold's release adds no step, and the next tap steps once.
      final back = await tester.startGesture(
        tester.getCenter(step(channel, up: false)),
      );
      await tester.pump(const Duration(milliseconds: 410));
      await back.up();
      await tester.pumpAndSettle();
      expect(shows(channel, '15'), findsOne);
      await tapStep(tester, channel, up: false);
      expect(shows(channel, '14'), findsOne);
    });

    testPage('the lowest note stops at the highest, and Cancel drops both', (
      tester,
    ) async {
      await act(tester, () => seedPenInstruments(rig));
      await act(
        tester,
        () => rig.settings.setMidiInput(
          keysId(),
          const MidiNoteInput(deviceId: 'USB controller', low: 60, high: 61),
        ),
      );
      await pumpInstruments(tester, rig);
      await openRow(tester, 'midi');
      await tester.pumpAndSettle();
      await tapStep(tester, low, up: true);
      expect(shows(low, 'C♯3'), findsOne);
      expect(stepOn(tester, low, up: true), isFalse);
      expect(stepOn(tester, high, up: false), isFalse);
      await tapStep(tester, high, up: true);
      expect(stepOn(tester, low, up: true), isTrue);
      await tap(tester, 'instruments_editor_cancel');
      expect(find.byKey(popup), findsNothing);
      final midi = rig.stored.byId(keysId())!.midi;
      expect((midi.low, midi.high), (60, 61));
    });

    testPage('a disconnected device says so and can be chosen, and more '
        'than fit scroll', (tester) async {
      for (final name in ['MIDI In', 'Pads', 'Keyboard', 'Organ']) {
        rig.connectDevice(name, name);
      }
      rig.disconnectDevice('Organ');
      await openMidi(tester);
      final organ = find.byKey(const Key('instruments_midi_port_Organ'));
      expect(
        find.descendant(of: organ, matching: find.text('Not connected')),
        findsOne,
      );
      await tester.ensureVisible(organ);
      await tester.pumpAndSettle();
      await tester.tap(organ);
      await tester.pumpAndSettle();
      await done(tester);
      expect(rig.stored.byId(keysId())!.midi.deviceId, 'Organ');
    });

    testPage('a pad is learned and listed in a popup of one size, and Cancel '
        'saves nothing, nested edits included', (tester) async {
      await openMidi(tester);
      final size = tester.getSize(find.byKey(popup));
      await tap(tester, 'instruments_midi_remapping');
      expect(find.text('No custom mappings.'), findsOneWidget);
      expect(tester.getSize(find.byKey(popup)), size);
      await tap(tester, 'instruments_mapping_add');
      expect(find.text('Pad or note'), findsOneWidget);
      expect(find.byKey(const Key('instruments_mapping_remove')), findsNothing);
      expect(tester.getSize(find.byKey(popup)), size);
      await tap(tester, 'instruments_mapping_learn');
      expect(find.text('Waiting for MIDI'), findsOneWidget);
      expect(find.text('Play the pad or note.'), findsOneWidget);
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
      expect(shows('instruments_mapping_cap', 'C1'), findsOneWidget);
      expect(find.text('USB controller · Channel 1'), findsOneWidget);
      await tap(tester, 'instruments_key_62');
      await tap(tester, 'instruments_mapping_keep');
      expect(shows('instruments_mapping_0', 'C1'), findsOne);
      expect(shows('instruments_mapping_0', 'D3'), findsOne);
      await tap(tester, 'instruments_editor_done');
      expect(find.byKey(midiPage), findsOne);
      // Cancel closes the popup; the remap never reaches the store.
      await tap(tester, 'instruments_editor_cancel');
      expect(find.byKey(popup), findsNothing);
      expect(rig.stored.byId(keysId())!.midi.remaps, isEmpty);
    });

    testPage('Back and a tap outside go back one page, and the encoder '
        'starts on each page', (tester) async {
      await openMidi(tester);
      expect(focusIn('instruments_midi_input_sheet'), isTrue);
      await tap(tester, 'instruments_midi_remapping');
      expect(focusIn('instruments_mapping_list'), isTrue);
      await tap(tester, 'instruments_mapping_add');
      expect(focusIn('instruments_mapping_editor'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(focusIn('instruments_mapping_list'), isTrue);
      await tester.tapAt(const Offset(20, 1060));
      await tester.pumpAndSettle();
      expect(find.byKey(midiPage), findsOne);
      await tester.tapAt(const Offset(20, 1060));
      await tester.pumpAndSettle();
      expect(find.byKey(popup), findsNothing);
    });

    testPage('Back with edits asks: Cancel stays, Save saves, a nested page '
        'applies to the popup', (tester) async {
      Future<void> back() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }

      await openMidi(tester);
      await tapStep(tester, channel, up: true);
      await tester.pumpAndSettle();
      await back();
      expect(find.text('Save your changes?'), findsOneWidget);
      await tap(tester, 'leave_cancel');
      expect(find.byKey(midiPage), findsOne);

      // Nothing changed on the nested page: Back goes straight back.
      await tap(tester, 'instruments_midi_remapping');
      await tap(tester, 'instruments_mapping_add');
      await tap(tester, 'instruments_key_62');
      await back();
      expect(find.text('Apply your changes?'), findsOneWidget);
      // A mapping without its pad cannot be kept.
      expect(
        tester
            .widget<SystemButton>(find.byKey(const Key('leave_save')))
            .onPressed,
        isNull,
      );
      await tap(tester, 'leave_discard');
      expect(find.byKey(const Key('instruments_mapping_list')), findsOne);
      await back();
      expect(find.byKey(midiPage), findsOne);

      // The write runs where the question was asked: with the rig's futures.
      await act(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.escape));
      await act(tester, () => tester.tap(find.byKey(const Key('leave_save'))));
      expect(find.byKey(popup), findsNothing);
      expect(rig.stored.byId(keysId())!.midi.channel, 2);
    });

    testPage('Learn stops while the question is open', (tester) async {
      await openMidi(tester);
      await tap(tester, 'instruments_midi_remapping');
      await tap(tester, 'instruments_mapping_add');
      await tap(tester, 'instruments_key_62');
      await tap(tester, 'instruments_mapping_learn_notes');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('leave_sheet')), findsOne);
      await act(
        tester,
        () => rig.sendMidi(
          'USB controller',
          const RawControllerInput(
            kind: ControllerSourceKind.midiNote,
            id: 40,
            value: 90,
          ),
        ),
      );
      await tap(tester, 'leave_cancel');
      expect(find.byKey(const Key('instruments_mapping_chip_62')), findsOne);
      expect(
        find.byKey(const Key('instruments_mapping_chip_40')),
        findsNothing,
      );
    });

    testPage("a tap outside with edits asks, and Don't save drops them", (
      tester,
    ) async {
      await openMidi(tester);
      await tapStep(tester, channel, up: true);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(20, 1060));
      await tester.pumpAndSettle();
      await tap(tester, 'leave_discard');
      expect(find.byKey(popup), findsNothing);
      expect(rig.stored.byId(keysId())!.midi.channel, 1);
    });
  });

  group('computer keys', () {
    Future<void> openKeys(
      WidgetTester tester, {
      bool computerKeys = false,
    }) async {
      await act(tester, () => seedPenInstruments(rig));
      await pumpInstruments(tester, rig, computerKeys: computerKeys);
      await openRow(tester, 'keys');
      await tester.pumpAndSettle();
    }

    testPage('the list shows the 13 default keys; Learn takes the next key '
        'and Done saves', (tester) async {
      await openKeys(tester);
      expect(
        find.text('Tap a key to change the notes it plays.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('instruments_mapping_12')), findsOne);
      await tap(tester, 'instruments_mapping_0');
      expect(find.text('Computer key'), findsOneWidget);
      await tap(tester, 'instruments_mapping_learn');
      expect(find.text('Press a key'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        find.text('Choose a letter, number or punctuation key.'),
        findsOneWidget,
      );
      // A listed key conflicts; Use these notes waits for another.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
      await tester.pumpAndSettle();
      expect(
        find.text('Already in the list. Change its notes there.'),
        findsOneWidget,
      );
      await tap(tester, 'instruments_mapping_keep');
      expect(find.byKey(const Key('instruments_mapping_editor')), findsOne);
      await tap(tester, 'instruments_mapping_learn');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.pumpAndSettle();
      await tap(tester, 'instruments_mapping_view_up');
      await tap(tester, 'instruments_key_76');
      await tap(tester, 'instruments_mapping_keep');
      await done(tester);
      final saved = rig.stored.byId(keysId())!.keys;
      expect(saved.enabled, isTrue);
      expect(saved.mappings.first, const KeyMapping(key: 'Z', notes: [60, 76]));
    });

    testPage('Escape ends Learn and keeps the key; Remove takes it out on '
        'Done', (tester) async {
      await openKeys(tester);
      await tap(tester, 'instruments_mapping_0');
      await tap(tester, 'instruments_mapping_learn');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Use another key'), findsOneWidget);
      expect(shows('instruments_mapping_cap', 'A'), findsOneWidget);
      await tap(tester, 'instruments_mapping_remove');
      expect(find.byKey(const Key('instruments_mapping_12')), findsNothing);
      expect(rig.stored.byId(keysId())!.keys.mappings, hasLength(13));
      await done(tester);
      final mappings = rig.stored.byId(keysId())!.keys.mappings;
      expect(mappings, hasLength(12));
      expect(mappings.first.key, 'W');
    });

    testPage('a key Learn waited for goes to the question instead', (
      tester,
    ) async {
      await openKeys(tester);
      await tap(tester, 'instruments_mapping_0');
      await tap(tester, 'instruments_key_64');
      await tap(tester, 'instruments_mapping_learn');
      await tester.tapAt(const Offset(20, 1060));
      await tester.pumpAndSettle();
      expect(focusIn('leave_sheet'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tap(tester, 'leave_save');
      expect(shows('instruments_mapping_0', 'A'), findsOne);
      expect(shows('instruments_mapping_0', 'C3 E3'), findsOne);
    });

    testPage('a full chord says how many notes fit; a chip takes one out', (
      tester,
    ) async {
      await openKeys(tester);
      await tap(tester, 'instruments_mapping_0');
      for (var note = 61; note < 60 + maxMappingNotes; note++) {
        await tap(tester, 'instruments_key_$note');
      }
      expect(
        find.text('Up to $maxMappingNotes notes. Take one out to add another.'),
        findsOneWidget,
      );
      await tap(tester, 'instruments_mapping_chip_60');
      expect(find.text('Tap the notes to play together.'), findsOneWidget);
    });

    testPage('a key held when Learn starts still ends when released', (
      tester,
    ) async {
      await openKeys(tester, computerKeys: true);
      await tap(tester, 'instruments_mapping_0');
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
      await tester.pumpAndSettle();
      expect(shows('instruments_mapping_cap', 'L'), findsOneWidget);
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
    await tapStep(tester, channel, up: true);
    await done(tester);
    // The sheet takes no taps while it saves.
    await tester.tap(
      find.byKey(const Key('instruments_midi_remapping')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.byKey(const Key('instruments_mapping_list')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tapAt(const Offset(20, 1060));
    await tester.pump();
    expect(find.byKey(const Key('instruments_midi_input_sheet')), findsOne);
    final cancel = tester.widget<BoardButton>(
      find.byKey(const Key('instruments_editor_cancel')),
    );
    expect(cancel.onTap, isNull);
    await act(tester, () async => rig.store.gate!.complete());
    expect(find.byKey(const Key('instruments_midi_input_sheet')), findsNothing);
    expect(rig.stored.byId(keysId())!.midi.channel, 2);
  });

  testPage('a change made elsewhere closes the sheet, and its question, and '
      'says so', (tester) async {
    await act(tester, () => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    final said = NoticeLog(
      tester.element(find.byType(InstrumentsPage)).read<NoticesCubit>(),
    );
    addTearDown(said.close);
    await openRow(tester, 'keys');
    await tester.pumpAndSettle();
    await tap(tester, 'instruments_mapping_0');
    await tap(tester, 'instruments_key_64');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('leave_sheet')), findsOne);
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
    expect(find.byKey(const Key('leave_sheet')), findsNothing);
    expect(find.byKey(const Key('instruments_popup')), findsNothing);
    expect(find.byKey(const Key('instruments_midi_device')), findsOne);
    expect(
      said.titles.single,
      'This instrument changed elsewhere, so its editor closed without '
      'saving.',
    );
  });

  testPage('a change made elsewhere while the sheet closes leaves the page '
      'open', (tester) async {
    await act(tester, () => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    final said = NoticeLog(
      tester.element(find.byType(InstrumentsPage)).read<NoticesCubit>(),
    );
    addTearDown(said.close);
    await openRow(tester, 'midi');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('instruments_editor_cancel')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byKey(const Key('instruments_popup')), findsOne);
    await act(
      tester,
      () => rig.settings.setMidiInput(
        keysId(),
        const MidiNoteInput(enabled: true, deviceId: 'USB controller'),
      ),
    );
    expect(find.byKey(const Key('instruments_popup')), findsNothing);
    expect(find.byKey(const Key('instruments_midi_device')), findsOne);
    expect(said.titles, isEmpty);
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
