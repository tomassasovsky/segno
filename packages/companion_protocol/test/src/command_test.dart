import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

import '../helpers/examples.dart';

void main() {
  group(Command, () {
    test('turns the same control whatever the value', () {
      expect(
        const SetTrackLevel(channel: 1, gain: 0.2).control,
        const SetTrackLevel(channel: 1, gain: 0.9).control,
      );
      expect(
        const SetKnob(chain: 'c', slot: 's', index: 1, setting: 0).control,
        const SetKnob(chain: 'c', slot: 's', index: 1, setting: 1).control,
      );
      expect(const SetTempo(90).control, const SetTempo(120).control);
      expect(const Play().control, const Stop().control);
    });

    test('turns another control on another track, input, pedal or knob', () {
      expect({
        const SetTrackLevel(channel: 1, gain: 0).control,
        const SetTrackLevel(channel: 2, gain: 0).control,
        const SetTrackPan(channel: 1, pan: 0).control,
        const SetInputRecords(input: 1, channel: 2, on: true).control,
        const SetInputRecords(input: 2, channel: 1, on: true).control,
        const SetKnob(chain: 'c', slot: 's', index: 1, setting: 0).control,
        const SetKnob(chain: 'c', slot: 's', index: 2, setting: 0).control,
        const SetKnob(chain: 'c', slot: 't', index: 1, setting: 0).control,
        const SetKnob(chain: 'd', slot: 's', index: 1, setting: 0).control,
      }, hasLength(9));
    });

    test('never shares one with a command of another kind but Play and '
        'Stop', () {
      final controls = {for (final command in commandExamples) command.control};
      expect(controls, hasLength(commandExamples.length - 1));
    });

    test('is itself, and not only what it turns', () {
      expect({
        const Play(),
        const Stop(),
        ...commandExamples,
      }, hasLength(commandExamples.length));
    });

    test('has no field that the message around it needs', () {
      for (final command in commandExamples) {
        expect(
          command.toJson().keys.toSet().intersection({'t', 'id', 'rev', 'at'}),
          isEmpty,
          reason: command.kind,
        );
      }
    });
  });

  group(LoadSound, () {
    test('without a sound asks for no pedals', () {
      const command = LoadSound(spot: 'track:0', sound: null);
      expect(Command.fromJson(command.toJson()), command);
    });
  });

  for (final command in const <Command>[
    SetTrackTiming(channel: 1, timing: null),
    SetLoopLength(channel: 1, bars: null),
    SetLoopLength(bars: 8),
    SetLayerFade(channel: 1, percent: null),
    SetLayerFade(percent: 30),
    SetPlaysOnce(channel: 1, once: null),
    SetPlaysOnce(once: true),
    SetFollowsTempo(channel: 1, follows: null),
    SetFollowsTempo(follows: false),
    SetPitchMode(channel: 1, pitch: null),
    SetPitchMode(pitch: PitchMode.followsSpeed),
    SetQuantize(channel: 1, quantize: null),
    SetQuantize(quantize: LoopQuantize(LoopQuantizeNote.quarter)),
  ]) {
    test('${command.runtimeType} leaves out what it does not have', () {
      expect(command.toJson().values, isNot(contains(null)));
      expect(Command.fromJson(command.toJson()), command);
    });
  }

  for (final command in const [
    SaveSound(spot: 'track:0', name: 'My voice'),
    RenameSound(spot: 'track:0', sound: 'mine-1', name: 'My voice'),
  ]) {
    test('${command.runtimeType} can replace nothing', () {
      expect(command.toJson(), isNot(contains('replacing')));
      expect(Command.fromJson(command.toJson()), command);
    });
  }
}
