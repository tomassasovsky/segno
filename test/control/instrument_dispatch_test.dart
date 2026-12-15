import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/model/interaction_mode.dart';

import '../instruments/helpers/instruments_control.dart';
import '../instruments/helpers/instruments_rig.dart';

/// Instrument notes and sustain assigned to the footswitches, the CTRL jacks
/// and MIDI (#1197), through the real note dispatcher.
void main() {
  late InstrumentsRig rig;
  late InstrumentsControl control;
  late String keys;

  Future<void> pump([int milliseconds = 10]) =>
      Future<void>.delayed(Duration(milliseconds: milliseconds));

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    await rig.settings.add(soundId: 'keys', name: 'Electric keys');
    await rig.tick();
    keys = rig.settings.confirmed.instruments.first.id;
    control = InstrumentsControl(rig);
    await control.load();
    await pump();
  });

  tearDown(() async {
    await control.close();
    await rig.dispose();
  });

  InstrumentNoteAction note(
    InstrumentHold hold, [
    List<int> notes = const [60],
  ]) => InstrumentNoteAction(instrument: keys, notes: notes, hold: hold);
  InstrumentSustainAction sustain(InstrumentHold hold) =>
      InstrumentSustainAction(instrument: keys, hold: hold);

  int voices() => rig.engine.snapshot().instruments.voices.first;
  bool sustained() => rig.instruments.notes.sustainedSlots.isNotEmpty;
  bool lit(PedalButton button) =>
      control.cubit.state.customLit[button] ?? false;

  Future<void> custom(ControlGesturePair pair, {int bank = 0}) async {
    await control.cubit.setPedalSetup(
      const PedalSetup().withCustom(PedalButton.track1, bank: bank, pair: pair),
    );
    control.cubit.setMode(InteractionMode.custom);
    await pump();
  }

  Future<void> foot({required bool down}) async {
    control.link.press(PedalButton.track1, down: down);
    await pump(40);
  }

  group('a Custom footswitch', () {
    test('While held sounds the chord until the foot lifts', () async {
      await custom(
        ControlGesturePair(press: note(InstrumentHold.held, [60, 64, 67])),
      );
      await foot(down: true);
      expect(voices(), 3);
      expect(lit(PedalButton.track1), isTrue);
      await foot(down: false);
      expect(voices(), 0);
      expect(lit(PedalButton.track1), isFalse);
    });

    test('Latch holds from one press to the next, across a bank change '
        'and another face', () async {
      await custom(ControlGesturePair(press: note(InstrumentHold.latch)));
      await foot(down: true);
      await foot(down: false);
      expect(voices(), 1);
      expect(lit(PedalButton.track1), isTrue);
      control.cubit.setMode(InteractionMode.record);
      await pump();
      expect(voices(), 1);
      control.cubit.setMode(InteractionMode.custom);
      await pump();
      await foot(down: true);
      await foot(down: false);
      expect(voices(), 0);
      expect(lit(PedalButton.track1), isFalse);
    });

    test('sustain holds a played note, While held and Latch', () async {
      await custom(ControlGesturePair(press: sustain(InstrumentHold.latch)));
      await foot(down: true);
      await foot(down: false);
      expect(sustained(), isTrue);
      await custom(ControlGesturePair(press: sustain(InstrumentHold.held)));
      expect(sustained(), isFalse);
      await foot(down: true);
      expect(sustained(), isTrue);
      await foot(down: false);
      expect(sustained(), isFalse);
    });

    test('changing the assignment ends its latch', () async {
      await custom(ControlGesturePair(press: note(InstrumentHold.latch)));
      await foot(down: true);
      await foot(down: false);
      expect(voices(), 1);
      await control.cubit.setPedalSetup(const PedalSetup());
      await pump();
      expect(voices(), 0);
    });

    test('Cut all sound and a removed instrument turn the light off', () async {
      await custom(ControlGesturePair(press: note(InstrumentHold.latch)));
      await foot(down: true);
      await foot(down: false);
      expect(lit(PedalButton.track1), isTrue);
      rig.engine.cutSound();
      await rig.tick();
      await pump();
      expect(voices(), 0);
      expect(lit(PedalButton.track1), isFalse);

      await foot(down: true);
      await foot(down: false);
      expect(lit(PedalButton.track1), isTrue);
      await rig.settings.remove(keys);
      await rig.tick();
      await pump();
      expect(lit(PedalButton.track1), isFalse);
    });

    test('an instrument that is gone refuses the press', () async {
      const gone = InstrumentNoteAction(
        instrument: 'gone',
        notes: [60],
        hold: InstrumentHold.held,
      );
      await custom(const ControlGesturePair(press: gone));
      final failures = control.cubit.state.assignedActionFailure;
      await foot(down: true);
      await foot(down: false);
      expect(control.cubit.state.assignedActionFailure, failures + 1);
      expect(control.cubit.state.assignedActionRefusal, gone);
    });

    test('the on-screen press that has no release leaves no note', () async {
      await custom(ControlGesturePair(press: note(InstrumentHold.held)));
      control.cubit.activateFootCustomPedal(PedalButton.track1);
      await pump();
      expect(voices(), 0);
    });

    test('losing the board ends what the foot held, not a latch', () async {
      await control.cubit.setPedalSetup(
        const PedalSetup()
            .withCustom(
              PedalButton.track1,
              bank: 0,
              pair: ControlGesturePair(press: note(InstrumentHold.held)),
            )
            .withCustom(
              PedalButton.track2,
              bank: 0,
              pair: ControlGesturePair(press: note(InstrumentHold.latch, [72])),
            ),
      );
      control.cubit.setMode(InteractionMode.custom);
      await pump();
      control.link.press(PedalButton.track2, down: true);
      await pump();
      control.link.press(PedalButton.track2, down: false);
      await foot(down: true);
      expect(voices(), 2);
      // A board this build does not trust is a board that went away.
      control.link.emit(
        const HelloMessage(
          protocolVersion: 99,
          firmwareMajor: 1,
          firmwareMinor: 0,
        ),
      );
      await pump();
      expect(voices(), 1);
    });

    test('a held note ends with its foot, whatever face is up', () async {
      await custom(ControlGesturePair(press: note(InstrumentHold.held)));
      await foot(down: true);
      control.cubit.setMode(InteractionMode.record);
      await pump();
      await foot(down: false);
      expect(voices(), 0);
    });
  });

  group('a CTRL switch', () {
    Future<void> plug(ExternalSwitchSetup setup) async {
      await control.cubit.setPedalSetup(
        const PedalSetup().copyWith(
          external: ExternalPedalSetup(
            jacks: {PedalCtrlJack.ctrl1: ExternalJackSetup(single: setup)},
          ),
        ),
      );
      control.ctrl(closed: false);
      await pump(40);
    }

    Future<void> contact({required bool closed}) async {
      control.ctrl(closed: closed);
      await pump(40);
    }

    test('While held follows a momentary contact', () async {
      await plug(
        ExternalSwitchSetup(
          gestures: ControlGesturePair(press: note(InstrumentHold.held)),
        ),
      );
      await contact(closed: true);
      expect(voices(), 1);
      await contact(closed: false);
      expect(voices(), 0);
    });

    test('While held follows a latching contact, closed to open', () async {
      await plug(
        ExternalSwitchSetup(
          hardware: ExternalSwitchHardware.latching,
          change: note(InstrumentHold.held),
        ),
      );
      await contact(closed: true);
      expect(voices(), 1);
      await contact(closed: false);
      expect(voices(), 0);
    });

    test('Latch ends when its assignment goes', () async {
      await plug(
        ExternalSwitchSetup(
          gestures: ControlGesturePair(press: note(InstrumentHold.latch)),
        ),
      );
      await contact(closed: true);
      await contact(closed: false);
      expect(voices(), 1);
      await control.cubit.setPedalSetup(const PedalSetup());
      await pump();
      expect(voices(), 0);
    });
  });

  group('a MIDI button', () {
    Future<MidiMapping> map(InstrumentAction action) async {
      rig.connectDevice('usb', 'USB pads');
      await pump();
      return await control.addMapping(
        MidiMapping(
          id: 'draft',
          source: MidiSource(
            device: 'usb',
            kind: ControllerSourceKind.midiCc,
            number: 21,
          ),
          behavior: MidiBehavior.momentary,
          controls: [MidiActionControl(key: action.key)],
        ),
      );
    }

    Future<void> send(int value) async {
      await rig.sendMidi(
        'usb',
        RawControllerInput(
          kind: ControllerSourceKind.midiCc,
          id: 21,
          value: value,
        ),
      );
      await pump();
    }

    test('While held sounds from press to release', () async {
      await map(note(InstrumentHold.held));
      await send(127);
      expect(voices(), 1);
      await send(0);
      expect(voices(), 0);
    });

    test('Latch holds until the next press or its mapping goes', () async {
      final mapping = await map(note(InstrumentHold.latch));
      await send(127);
      await send(0);
      expect(voices(), 1);
      await send(127);
      await send(0);
      expect(voices(), 0);
      await send(127);
      await send(0);
      expect(voices(), 1);
      await control.cubit.deleteMidiMapping(mapping.id);
      await pump();
      expect(voices(), 0);
    });
  });

  test('the rig lists what each instrument offers', () async {
    await rig.settings.setButtonNotes(keys, const [48, 55]);
    await pump();
    final state = control.cubit.state.rig;
    expect(state.instrumentNotes, {
      keys: [48, 55],
    });
    expect(state.instrumentNames[keys], 'Electric keys');
    expect(state.actionResolves(note(InstrumentHold.held)), isTrue);
    expect(
      state.actionResolves(
        const InstrumentSustainAction(
          instrument: 'gone',
          hold: InstrumentHold.held,
        ),
      ),
      isFalse,
    );
    expect(state.actionResolves(const UnavailableAction('x')), isFalse);
  });
}
