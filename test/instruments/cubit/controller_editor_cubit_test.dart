import 'dart:async';

import 'package:controller_repository/controller_repository.dart'
    show ControllerSourceKind, RawControllerInput;
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/cubit/controller_editor_cubit.dart';
import 'package:segno_engine/segno_engine.dart' show MidiRemapKind;

import '../helpers/instruments_rig.dart';

RawControllerInput note(int number, {int value = 100, int channel = 0}) =>
    RawControllerInput(
      kind: ControllerSourceKind.midiNote,
      id: number,
      value: value,
      midiChannel: channel,
    );

void main() {
  late InstrumentsRig rig;
  late String keys;
  late String kit;
  final cubits = <ControllerEditorCubit>[];

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  ControllerEditorCubit editor(ControllerKind kind, {String? id}) {
    final cubit = ControllerEditorCubit(
      settings: rig.settings,
      midi: rig.midi,
      instrumentId: id ?? keys,
      kind: kind,
    );
    cubits.add(cubit);
    return cubit;
  }

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    await rig.settings.add(soundId: 'keys', name: 'Electric keys');
    await rig.settings.add(soundId: 'drums', name: 'Acoustic kit');
    keys = rig.settings.confirmed.instruments.first.id;
    kit = rig.settings.confirmed.instruments.last.id;
    rig
      ..connectDevice('usb', 'USB controller')
      ..connectDevice('pads', 'Pad controller');
  });

  tearDown(() async {
    for (final cubit in cubits) {
      await cubit.close();
    }
    cubits.clear();
    await rig.dispose();
  });

  group('MIDI input', () {
    test('lists every device with its online state', () async {
      rig
        ..connectDevice('gone', 'Keyboard')
        ..disconnectDevice('gone');
      final cubit = editor(ControllerKind.midi);
      expect(cubit.state.ports, const [
        MidiPort(id: 'usb', name: 'USB controller', online: true),
        MidiPort(id: 'pads', name: 'Pad controller', online: true),
        MidiPort(id: 'gone', name: 'Keyboard', online: false),
      ]);
      rig.disconnectDevice('pads');
      await settle();
      expect(cubit.state.ports[1].online, isFalse);
    });

    test('fields clamp with the encoder', () {
      final cubit = editor(ControllerKind.midi)..setChannel(17);
      expect(cubit.state.midi.channel, 16);
      cubit.setChannel(-2);
      expect(cubit.state.midi.channel, isNull);
      cubit.setChannel(3);
      expect(cubit.state.midi.channel, 3);
      cubit.setHigh(200);
      expect(cubit.state.midi.high, 127);
      cubit
        ..setLow(70)
        ..setHigh(40);
      expect(cubit.state.midi.high, 70);
      cubit.setLow(90);
      expect(cubit.state.midi.low, 70);
      cubit.setLow(-5);
      expect(cubit.state.midi.low, 0);
    });

    test('names the instruments it layers with', () async {
      await rig.settings.setMidiInput(
        kit,
        const MidiNoteInput(
          enabled: true,
          layer: true,
          deviceId: 'usb',
          low: 36,
          high: 51,
        ),
      );
      final cubit = editor(ControllerKind.midi)..selectDevice('usb');
      expect(cubit.state.layered, ['Acoustic kit']);
      cubit.setLow(60);
      expect(cubit.state.layered, isEmpty);
      cubit
        ..setLow(0)
        ..selectDevice('pads');
      expect(cubit.state.layered, isEmpty);
    });

    test('Cancel of the remaps discards a remap added inside', () async {
      final cubit = editor(ControllerKind.midi)
        ..selectDevice('pads')
        ..openRemaps()
        ..addMapping()
        ..learnSource();
      await rig.sendMidi('pads', note(36, channel: 9));
      cubit
        ..toggleNote(60)
        ..keepMapping();
      expect(cubit.state.midi.remaps, hasLength(1));
      cubit.cancelRemaps();
      expect(cubit.state.page, ControllerPage.main);
      expect(cubit.state.midi.remaps, isEmpty);
      await cubit.done();
      expect(rig.stored.byId(keys)!.midi.remaps, isEmpty);
      expect(rig.stored.byId(keys)!.midi.deviceId, 'pads');
    });

    test('Remove takes the edited remap out, saved on Done', () async {
      await rig.settings.setMidiInput(
        keys,
        const MidiNoteInput(
          deviceId: 'pads',
          remaps: [
            NoteRemap(trigger: RemapTrigger.note, number: 36, notes: [60]),
            NoteRemap(trigger: RemapTrigger.note, number: 38, notes: [62]),
          ],
        ),
      );
      final cubit = editor(ControllerKind.midi)
        ..openRemaps()
        ..editMapping(0)
        ..removeMapping();
      expect(cubit.state.page, ControllerPage.remaps);
      expect(rig.stored.byId(keys)!.midi.remaps, hasLength(2));
      cubit.keepRemaps();
      await cubit.done();
      expect(rig.stored.byId(keys)!.midi.remaps.single.number, 38);
    });

    test('a device Learn chose is undone by each Cancel', () async {
      final cubit = editor(ControllerKind.midi)
        ..openRemaps()
        ..addMapping()
        ..learnSource();
      await rig.sendMidi('usb', note(36));
      expect(cubit.state.editor!.device, 'usb');
      expect(cubit.state.midi.deviceId, isNull);
      cubit.cancelMapping();
      expect(cubit.state.midi.deviceId, isNull);
      cubit
        ..addMapping()
        ..learnSource();
      await rig.sendMidi('usb', note(38));
      cubit
        ..toggleNote(60)
        ..keepMapping();
      expect(cubit.state.midi.deviceId, 'usb');
      cubit.cancelRemaps();
      expect(cubit.state.midi.deviceId, isNull);
      expect(cubit.state.midi.remaps, isEmpty);
    });

    test('Cancel of the sheet saves nothing', () async {
      final cubit = editor(ControllerKind.midi)
        ..selectDevice('pads')
        ..setChannel(10);
      await cubit.close();
      expect(rig.stored.byId(keys)!.midi, const MidiNoteInput());
    });

    test('Done publishes one compiled table', () async {
      await rig.settings.setMidiInput(
        keys,
        const MidiNoteInput(enabled: true, deviceId: 'pads'),
      );
      rig.plug('pads');
      await rig.tick();
      final cubit = editor(ControllerKind.midi)
        ..setChannel(10)
        ..setLow(36)
        ..setHigh(51)
        ..openRemaps()
        ..addMapping()
        ..learnSource();
      await rig.sendMidi('pads', note(36, channel: 9));
      cubit
        ..toggleNote(60)
        ..toggleNote(64)
        ..keepMapping()
        ..keepRemaps();
      final before = rig.engine.instrumentCalls
          .where((c) => c == 'setInstrumentRoutes')
          .length;
      await cubit.done();
      await rig.tick();
      final published = rig.engine.instrumentCalls
          .where((c) => c == 'setInstrumentRoutes')
          .length;
      expect(published - before, 1);
      expect(cubit.state.finished, isTrue);
      final stored = rig.stored.byId(keys)!.midi;
      expect(stored.enabled, isTrue, reason: 'the toggle stays');
      expect(stored.channel, 10);
      expect((stored.low, stored.high), (36, 51));
      final route = rig.engine.simulatedRoutes.firstWhere(
        (r) => r.remaps.isNotEmpty,
      );
      expect(route.channel, 10);
      expect(route.remaps.single.kind, MidiRemapKind.note);
      expect(route.remaps.single.number, 36);
      expect(route.remaps.single.notes, [60, 64]);
    });

    test('a refused save keeps the sheet open and says so', () async {
      rig.store.failing.add('instruments.working_copy');
      final cubit = editor(ControllerKind.midi)..setChannel(4);
      await cubit.done();
      expect(cubit.state.finished, isFalse);
      expect(cubit.state.failures, 1);
      expect(cubit.state.saving, isFalse);
    });
  });

  group('Learn', () {
    test('of a pad note, from the instrument device', () async {
      final cubit = editor(ControllerKind.midi)
        ..selectDevice('pads')
        ..openRemaps()
        ..addMapping()
        ..learnSource();
      expect(cubit.state.editor!.learning, MappingLearn.source);
      // Another device and a release do not teach it.
      await rig.sendMidi('usb', note(40));
      await rig.sendMidi('pads', note(36, value: 0, channel: 9));
      expect(cubit.state.editor!.source, isNull);
      await rig.sendMidi('pads', note(36, channel: 9));
      expect(
        cubit.state.editor!.source,
        const MidiSource(trigger: RemapTrigger.note, number: 36, channel: 10),
      );
      expect(cubit.state.editor!.learning, isNull);
    });

    test('of a controller chooses the device played when none is', () async {
      final cubit = editor(ControllerKind.midi)
        ..openRemaps()
        ..addMapping()
        ..learnSource();
      await rig.sendMidi(
        'usb',
        const RawControllerInput(
          kind: ControllerSourceKind.midiCc,
          id: 20,
          value: 127,
        ),
      );
      expect(cubit.state.midi.deviceId, isNull, reason: 'until Use mapping');
      expect(cubit.state.editor!.device, 'usb');
      expect(
        cubit.state.editor!.source,
        const MidiSource(
          trigger: RemapTrigger.controller,
          number: 20,
          channel: 1,
        ),
      );
      cubit
        ..toggleNote(40)
        ..keepMapping();
      expect(cubit.state.midi.deviceId, 'usb');
    });

    test('of a three-note chord', () async {
      final cubit = editor(ControllerKind.keys)
        ..addMapping()
        ..learnNotes();
      await rig.sendMidi('usb', note(67));
      await rig.sendMidi('usb', note(60));
      await rig.sendMidi('pads', note(64));
      await rig.sendMidi('usb', note(60, value: 0));
      expect(cubit.state.editor!.notes, [60, 64, 67]);
      cubit.learnNotes();
      await rig.sendMidi('usb', note(72));
      expect(cubit.state.editor!.notes, [60, 64, 67]);
    });

    test('of a key takes letters, numbers and punctuation only', () {
      final cubit = editor(ControllerKind.keys)
        ..addMapping()
        ..learnSource()
        ..learnKey('Enter');
      expect(cubit.state.editor!.keyRefused, isTrue);
      expect(cubit.state.editor!.source, isNull);
      cubit.learnKey(' ');
      expect(cubit.state.editor!.source, isNull);
      cubit.learnKey(';');
      expect(cubit.state.editor!.source, const KeySource(';'));
      expect(cubit.state.editor!.keyRefused, isFalse);
      expect(cubit.state.editor!.learning, isNull);
      cubit
        ..learnSource()
        ..learnKey('z');
      expect(cubit.state.editor!.source, const KeySource('Z'));
    });

    test('a key already mapped is a conflict until it changes', () {
      final cubit = editor(ControllerKind.keys)
        ..addMapping()
        ..learnSource()
        ..learnKey('a')
        ..toggleNote(48);
      expect(cubit.state.conflict, isTrue);
      expect(cubit.state.canKeep, isFalse);
      cubit
        ..learnSource()
        ..learnKey('z');
      expect(cubit.state.conflict, isFalse);
      expect(cubit.state.canKeep, isTrue);
      // A row is no conflict with itself.
      cubit
        ..cancelMapping()
        ..editMapping(0);
      expect(cubit.state.conflict, isFalse);
    });
  });

  group('a change made elsewhere closes the sheet unsaved', () {
    test('a session load replacing the instrument', () async {
      final cubit = editor(ControllerKind.keys)
        ..editMapping(0)
        ..removeMapping();
      await rig.settings.setComputerKeys(
        keys,
        const ComputerKeys(
          mappings: [
            KeyMapping(key: 'Q', notes: [50]),
          ],
        ),
      );
      await settle();
      expect(cubit.state.dropped, isTrue);
      await cubit.done();
      expect(rig.stored.byId(keys)!.keys.mappings.single.key, 'Q');
    });

    test('the instrument going', () async {
      final cubit = editor(ControllerKind.midi, id: kit);
      await rig.settings.remove(kit);
      await settle();
      expect(cubit.state.dropped, isTrue);
    });

    test(
      'but not its own save, nor a change to what it does not edit',
      () async {
        final cubit = editor(ControllerKind.midi)..setChannel(5);
        await rig.settings.setComputerKeys(keys, const ComputerKeys());
        await settle();
        expect(cubit.state.dropped, isFalse);
        await cubit.done();
        await settle();
        expect(cubit.state.dropped, isFalse);
        expect(cubit.state.finished, isTrue);
      },
    );

    test('nor the Played by toggle, in flight as the sheet opens', () async {
      rig.store.gate = Completer<void>();
      final toggle = rig.settings.setMidiInput(
        keys,
        const MidiNoteInput(enabled: true),
      );
      await settle();
      final cubit = editor(ControllerKind.midi);
      rig.store.gate!.complete();
      await toggle;
      await settle();
      expect(cubit.state.dropped, isFalse);
      // A later toggle is no change to what the sheet edits either.
      await rig.settings.setMidiInput(keys, const MidiNoteInput());
      await settle();
      expect(cubit.state.dropped, isFalse);
      cubit.setChannel(7);
      await cubit.done();
      expect(cubit.state.finished, isTrue);
      expect(rig.stored.byId(keys)!.midi.channel, 7);
    });

    test('a newer write during Done that supersedes it', () async {
      final cubit = editor(ControllerKind.midi)..setChannel(5);
      // Another write in flight, so Done's waits behind it.
      rig.store.gate = Completer<void>();
      final first = rig.settings.setComputerKeys(kit, const ComputerKeys());
      await settle();
      final saving = cubit.done();
      await settle();
      expect(cubit.state.saving, isTrue);
      final newer = rig.settings.setMidiInput(
        keys,
        const MidiNoteInput(deviceId: 'pads', channel: 9),
      );
      rig.store.gate!.complete();
      await first;
      await saving;
      await newer;
      await settle();
      expect(cubit.state.finished, isFalse);
      expect(cubit.state.dropped, isTrue);
      expect(rig.stored.byId(keys)!.midi.channel, 9);
    });

    test('a failed save keeps watching', () async {
      rig.store.failing.add('instruments.working_copy');
      final cubit = editor(ControllerKind.midi)..setChannel(5);
      await cubit.done();
      expect(cubit.state.failures, 1);
      expect(cubit.state.dropped, isFalse);
      // A session load replaces the instruments.
      rig.instruments.apply(const InstrumentsWorkingCopy());
      await settle();
      expect(cubit.state.dropped, isTrue);
    });
  });

  test('no edit takes while Done saves', () async {
    final cubit = editor(ControllerKind.midi)..setChannel(5);
    rig.store.gate = Completer<void>();
    final saving = cubit.done();
    await settle();
    final before = cubit.state;
    cubit
      ..setChannel(9)
      ..selectDevice('usb')
      ..setLow(20)
      ..openRemaps()
      ..addMapping();
    expect(cubit.state, before);
    rig.store.gate!.complete();
    await saving;
    expect(cubit.state.finished, isTrue);
    expect(rig.stored.byId(keys)!.midi.channel, 5);
    expect(rig.stored.byId(keys)!.midi.deviceId, isNull);
  });

  group('computer keys', () {
    test('a new instrument has the 13 default rows', () {
      final cubit = editor(ControllerKind.keys);
      expect(cubit.state.keys.map((k) => k.key).join(), 'AWSEDFTGYHUJK');
      expect(
        [for (final k in cubit.state.keys) ...k.notes],
        [for (var n = 60; n <= 72; n++) n],
      );
    });

    test('edit, add and remove rows, saved as one on Done', () async {
      final cubit = editor(ControllerKind.keys)..editMapping(0);
      expect(cubit.state.editor!.notes, [60]);
      cubit
        ..toggleNote(64)
        ..toggleNote(67)
        ..keepMapping()
        ..editMapping(1)
        ..removeMapping();
      expect(cubit.state.page, ControllerPage.main);
      cubit
        ..addMapping()
        ..learnSource()
        ..learnKey('l')
        ..toggleNote(127)
        ..keepMapping();
      expect(cubit.state.keys.first.notes, [60, 64, 67]);
      expect(cubit.state.keys.last, const KeyMapping(key: 'L', notes: [127]));
      expect(cubit.state.keys, hasLength(13));
      await cubit.done();
      expect(rig.stored.byId(keys)!.keys.mappings, cubit.state.keys);
    });

    test('a mapping holds at most the engine chord size', () {
      final cubit = editor(ControllerKind.keys)..editMapping(0);
      for (var n = 61; n < 80; n++) {
        cubit.toggleNote(n);
      }
      expect(cubit.state.editor!.notes, hasLength(maxMappingNotes));
      expect(cubit.state.notesFull, isTrue);
    });

    test('the keyboard view pages by octaves within MIDI', () {
      final cubit = editor(ControllerKind.keys)..addMapping();
      expect(cubit.state.editor!.viewBase, 60);
      cubit.pageView(-9);
      expect(cubit.state.editor!.viewBase, 0);
      cubit.pageView(20);
      expect(cubit.state.editor!.viewBase, 96);
      cubit
        ..cancelMapping()
        ..editMapping(12);
      expect(cubit.state.editor!.viewBase, 72);
    });
  });
}
