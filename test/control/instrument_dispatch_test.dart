import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart'
    show MidiNoteInput, SoundFamily;
import 'package:looper_repository/looper_repository.dart' show EngineConfig;
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_availability.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/pedal_lights.dart';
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
    test('Next and Previous instrument change the one the keyboard plays, and '
        'are told when there is only one', () async {
      String? chosen() => rig.instruments.state.chosen?.name;
      const usb = MidiNoteInput(enabled: true, deviceId: 'usb');
      await rig.settings.setMidiInput(keys, usb);
      await custom(
        const ControlGesturePair(
          press: CommandAction(ControlCommand.instrumentNext),
        ),
      );
      Future<void> stomp() async {
        await foot(down: true);
        await foot(down: false);
      }

      await stomp();
      expect(chosen(), 'Electric keys');
      expect(control.cubit.state.assignedActionFailure, 1);

      await rig.settings.add(soundId: 'pad', name: 'Pad');
      await rig.settings.setMidiInput(
        rig.settings.confirmed.instruments.last.id,
        usb,
      );
      await stomp();
      expect(chosen(), 'Pad');
      await stomp();
      expect(chosen(), 'Electric keys');
      await custom(
        const ControlGesturePair(
          press: CommandAction(ControlCommand.instrumentPrevious),
        ),
      );
      await stomp();
      expect(chosen(), 'Pad');
      expect(control.cubit.state.assignedActionFailure, 1);
    });

    test('Previous instrument goes back among three', () async {
      const usb = MidiNoteInput(enabled: true, deviceId: 'usb');
      await rig.settings.add(soundId: 'pad', name: 'Pad');
      await rig.settings.add(soundId: 'keys', name: 'Third');
      for (final instrument in [...rig.settings.confirmed.instruments]) {
        await rig.settings.setMidiInput(instrument.id, usb);
      }
      expect(rig.instruments.state.choices, hasLength(3));
      await custom(
        const ControlGesturePair(
          press: CommandAction(ControlCommand.instrumentPrevious),
        ),
      );

      await foot(down: true);
      await foot(down: false);

      expect(rig.instruments.state.chosen?.name, 'Third');
    });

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

    test('its light goes dark when its instrument is removed, with nothing '
        'else happening', () async {
      control.link.hello();
      await custom(ControlGesturePair(press: note(InstrumentHold.latch)));
      expect(control.link.lastFrame!.isDim(PedalButton.track1), isTrue);
      await rig.settings.remove(keys);
      await pump();
      expect(control.link.lastFrame!.isLit(PedalButton.track1), isFalse);
    });

    test('a latch played and let go goes dark with its instrument, and leaves '
        'the light to a Hold that is on', () async {
      Future<void> playThenRemove(ControlAction? hold) async {
        await custom(
          ControlGesturePair(press: note(InstrumentHold.latch), hold: hold),
        );
        for (var press = 0; press < 2; press++) {
          await foot(down: true);
          await foot(down: false);
        }
        expect(control.link.lastFrame!.isDim(PedalButton.track1), isTrue);
        await rig.settings.remove(keys);
        await rig.tick();
        await pump();
      }

      await playThenRemove(null);
      expect(control.link.lastFrame!.isLit(PedalButton.track1), isFalse);

      await rig.settings.add(soundId: 'keys', name: 'Electric keys');
      await rig.tick();
      await pump();
      keys = rig.settings.confirmed.instruments.first.id;
      await playThenRemove(const SelectTrackAction(0));
      expect(control.link.lastFrame!.isOn(PedalButton.track1), isTrue);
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

  group("an instrument's parameter", () {
    late String pad;
    late int index;
    late InstrumentParamTarget cutoff;

    setUp(() async {
      await rig.settings.add(soundId: 'pad', name: 'Pad');
      await rig.tick();
      pad = rig.settings.confirmed.instruments.last.id;
      index = rig.instruments
          .parametersOf('pad')
          .indexWhere((p) => p.key == 'cutoff');
      cutoff = InstrumentParamTarget(pad, 'cutoff');
      await pump();
    });

    double playing() => rig.engine.simulatedParams(1)[index];
    double saved() => rig.stored.byId(pad)!.params[index];

    Future<void> plug(ExternalJackSetup setup) async {
      await control.cubit.setPedalSetup(
        const PedalSetup().copyWith(
          external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: setup}),
        ),
      );
      await pump(40);
    }

    Future<void> sweep(int value) async {
      control.link.emit(
        CtrlMessage(
          jack: PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.expression,
          value: value,
        ),
      );
      await pump(40);
    }

    Future<void> button({required bool down}) async {
      control.ctrl(closed: down);
      await pump(40);
    }

    Future<void> holdAt(double active, {required double inactive}) async {
      await plug(
        ExternalJackSetup(
          single: ExternalSwitchSetup(
            controls: ExternalControls(
              parameters: [
                ExternalParameter(
                  target: cutoff,
                  active: active,
                  inactive: inactive,
                  condition: ExternalValueCondition.heldReleased,
                ),
              ],
            ),
          ),
        ),
      );
      await button(down: false);
    }

    test('an expression pedal and the slider share its range and default, '
        'and the pedal saves where it stops', () async {
      expect(playing(), rig.instruments.soundDefaults('pad')![index]);
      await plug(
        ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            calibration: ExpressionCalibration(heel: 0, toe: 255),
            mappings: [ExpressionMapping(target: cutoff)],
          ),
        ),
      );
      await sweep(0);
      await sweep(255);
      expect(playing(), 100);
      expect(saved(), 100);
      await sweep(0);
      expect(playing(), 0);
      expect(saved(), 0);
      rig.instruments.setParamDraft(pad, index, 100);
      await rig.settings.commitParams(pad);
      expect(playing(), 100);
    });

    test('a held button plays its value and saves the released one', () async {
      await holdAt(1, inactive: .2);
      await button(down: true);
      expect(playing(), 100);
      expect(saved(), closeTo(20, 1e-9));
      // Another edit made meanwhile does not save the held value.
      await rig.settings.rename(pad, 'Warm pad');
      expect(playing(), 100);
      expect(saved(), closeTo(20, 1e-9));
      await button(down: false);
      expect(playing(), closeTo(20, 1e-9));
      expect(rig.stored.byId(pad)!.name, 'Warm pad');
    });

    test(
      'moving its slider while the button is held keeps the slider',
      () async {
        await holdAt(1, inactive: .2);
        await button(down: true);
        rig.instruments.setParamDraft(pad, index, 64);
        await rig.settings.commitParams(pad);
        await pump(40);
        expect((playing(), saved()), (64, 64));
        await button(down: false);
        expect((playing(), saved()), (64, 64));
      },
    );

    test('a restarted device ends what a button held', () async {
      await holdAt(1, inactive: .2);
      await button(down: true);
      expect(playing(), 100);
      rig.looper
        ..stopEngine()
        ..startEngine(const EngineConfig());
      await pump(40);
      expect(playing(), closeTo(20, 1e-9));
      expect(saved(), closeTo(20, 1e-9));
    });

    test('it goes with its instrument and with its sound', () async {
      final rigNow = control.cubit.state.rig;
      expect(rigNow.instrumentParams.keys, contains(cutoff));
      await rig.settings.chooseSound(pad, 'bass');
      await pump(40);
      final has = rig.instruments
          .parametersOf('bass')
          .any((p) => p.key == 'cutoff');
      expect(control.cubit.state.rig.instrumentParams.containsKey(cutoff), has);
      await rig.settings.remove(pad);
      await pump(40);
      expect(control.cubit.state.rig.instrumentParams, isNot(contains(cutoff)));
      expect(rig.settings.paramOf((instrument: pad, key: 'cutoff')), isNull);
    });

    test('the target picker offers it under its instrument, named as its '
        'slider', () {
      final l10n = lookupAppLocalizations(const Locale('en'));
      final place = expressionDestinations(
        l10n,
        const [],
        ControlAvailability(rig: control.cubit.state.rig),
      ).singleWhere((d) => d.label == 'Pad');
      expect(place.kind, ExpressionDestinationKind.instruments);
      expect(place.controls.map((c) => c.label), [
        'Volume',
        'Pan',
        for (final p in rig.instruments.parametersOf('pad'))
          parameterName(l10n, SoundFamily.synths, p.key),
      ]);
      expect(
        controlValueReadout(l10n, cutoff, .42, fadeUnit: FadeUnit.loops),
        '42%',
      );
      expect(
        valueTargetLabel(l10n, const [], control.cubit.state.rig, cutoff),
        'Pad · Cutoff',
      );
      expect(
        valueTargetLabel(l10n, const [], const ControlRig(), cutoff),
        'Removed instrument · Cutoff',
      );
    });

    test('MIDI learn moves it with a CC', () async {
      rig.connectDevice('usb', 'USB pads');
      await control.addMapping(
        MidiMapping(
          id: 'draft',
          source: MidiSource(
            device: 'usb',
            kind: ControllerSourceKind.midiCc,
            number: 21,
            channel: 0,
          ),
          behavior: MidiBehavior.momentary,
          controls: [
            MidiParameterControl(
              key: cutoff.canonicalString(),
              high: 1,
              low: 0,
            ),
          ],
        ),
      );
      await rig.sendMidi(
        'usb',
        const RawControllerInput(
          kind: ControllerSourceKind.midiCc,
          id: 21,
          value: 127,
        ),
      );
      await pump(40);
      expect(playing(), 100);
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
