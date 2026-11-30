import 'package:controller_source/controller_source.dart';
import 'package:test/test.dart';

void main() {
  group('ControllerSourceKind', () {
    test('names console and continuous controls', () {
      expect(ControllerSourceKind.consoleSwitch.isConsoleCtrl, isTrue);
      expect(ControllerSourceKind.consoleExpression.isConsoleCtrl, isTrue);
      expect(ControllerSourceKind.midiCc.isConsoleCtrl, isFalse);
      expect(ControllerSourceKind.midiCc.isContinuous, isTrue);
      expect(ControllerSourceKind.consoleExpression.isContinuous, isTrue);
      expect(ControllerSourceKind.midiNote.isContinuous, isFalse);
      expect(ControllerSourceKind.midiProgram.isContinuous, isFalse);
    });

    test('fromName reads a known name and rejects the rest', () {
      expect(
        ControllerSourceKind.fromName('midiProgram'),
        ControllerSourceKind.midiProgram,
      );
      expect(ControllerSourceKind.fromName('nope'), isNull);
      expect(ControllerSourceKind.fromName(null), isNull);
    });
  });

  group('MappingTrigger', () {
    const omni = MappingTrigger(kind: ControllerSourceKind.midiCc, id: 21);
    const scoped = MappingTrigger(
      kind: ControllerSourceKind.midiCc,
      id: 21,
      midiChannel: 4,
    );

    test('matches kind, number, and channel unless omni', () {
      const same = RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: 21,
        value: 1,
        midiChannel: 4,
      );
      const otherKind = RawControllerInput(
        kind: ControllerSourceKind.midiNote,
        id: 21,
        value: 1,
      );
      const otherChannel = RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: 21,
        value: 1,
        midiChannel: 3,
      );

      expect(omni.matches(same), isTrue);
      expect(omni.matches(otherKind), isFalse);
      expect(scoped.matches(same), isTrue);
      expect(scoped.matches(otherChannel), isFalse);
    });

    test('json omits an omni channel and rejects a bad map', () {
      expect(omni.toJson(), {'kind': 'midiCc', 'id': 21});
      expect(scoped.toJson(), {'kind': 'midiCc', 'id': 21, 'channel': 4});
      expect(
        MappingTrigger.fromJson({'kind': 'midiCc', 'id': 21, 'channel': 4}),
        scoped,
      );
      expect(MappingTrigger.fromJson({'kind': 'nope', 'id': 1}), isNull);
      expect(MappingTrigger.fromJson({'kind': 'midiCc'}), isNull);
      expect(MappingTrigger.fromJson({'kind': 'midiCc', 'id': 'x'}), isNull);
      expect(MappingTrigger.fromJson({'kind': 'midiCc', 'id': -1}), isNull);
      expect(MappingTrigger.fromJson({'kind': 'midiCc', 'id': 128}), isNull);
      expect(
        MappingTrigger.fromJson({'kind': 'midiCc', 'id': 1, 'channel': 'x'}),
        isNull,
      );
      expect(
        MappingTrigger.fromJson({'kind': 'midiCc', 'id': 1, 'channel': 16}),
        isNull,
      );
      expect(
        MappingTrigger.fromJson({'kind': 'midiCc', 'id': 1, 'channel': -1}),
        isNull,
      );
      expect(omni.toString(), 'MappingTrigger(midiCc#21)');
      expect(scoped.toString(), 'MappingTrigger(midiCc#21@4)');
    });
  });

  group('RawControllerInput', () {
    test('press, triggers, and message equality', () {
      const input = RawControllerInput(
        kind: ControllerSourceKind.midiNote,
        id: 60,
        value: 0,
        midiChannel: 2,
      );
      const session = MidiInputSession('dev', 3);

      expect(input.isPress, isFalse);
      expect(
        input.trigger,
        const MappingTrigger(kind: ControllerSourceKind.midiNote, id: 60),
      );
      expect(input.channelTrigger.midiChannel, 2);
      expect(input.toString(), 'RawControllerInput(midiNote#60@2 = 0)');
      expect(
        const RawControllerInput(
          kind: ControllerSourceKind.midiNote,
          id: 60,
          value: 0,
          midiChannel: 2,
        ),
        isNot(
          const RawControllerInput(
            kind: ControllerSourceKind.midiNote,
            id: 60,
            value: 1,
            midiChannel: 2,
          ),
        ),
      );
      expect(
        const MidiInputMessage(session, input, timestampMicros: 5),
        const MidiInputMessage(
          MidiInputSession('dev', 3),
          input,
          timestampMicros: 5,
        ),
      );
      expect(
        const MidiInputMessage(session, input),
        isNot(const MidiInputMessage(session, input, timestampMicros: 5)),
      );
      expect(
        const MidiInputSession('dev', 3),
        isNot(const MidiInputSession('other', 3)),
      );
      const unavailable = ControllerSourceUnavailable(
        MappingTrigger(kind: ControllerSourceKind.consoleSwitch, id: 1),
      );
      expect(unavailable.trigger.id, 1);
      expect(
        unavailable,
        isNot(
          const ControllerSourceUnavailable(
            MappingTrigger(kind: ControllerSourceKind.consoleSwitch, id: 0),
          ),
        ),
      );
    });
  });
}
