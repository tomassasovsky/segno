import 'dart:convert';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../helpers/examples.dart';

/// The commands, as the plan's table names them.
const _kinds = {
  'trackLevel', 'trackPan', 'trackMute', //
  'inputLevel', 'inputPan', 'inputMute', 'inputRecords',
  'inputHeard', 'monitorThrough', 'trackSolo',
  'playsIn',
  'outputLevel', 'outputPan', 'outputMute', 'outputMono',
  'backingLevel', 'backingPan', 'clickPan',
  'spotName', 'trails', 'fadeTime', 'fadeUnit', 'trackReversed',
  'footswitch',
  'tempo', 'signature', 'loopBars',
  'clickMode', 'clickLevel', 'recordTiming',
  'trackTiming', 'takeStart', 'secondPress', 'loopLength', 'layerFade',
  'trackStart', 'trackStop', 'stopInTracks',
  'playsOnce', 'followsTempo', 'pitchMode', 'quantize',
  'loopMode', 'timingSource', 'rhythmTrack',
  'play', 'stop',
  'pedalOn', 'knob', 'pedalAdd', 'pedalRemove', 'pedalMove', 'pedalSwap',
  'pedalCopy', 'pedalReset', 'pedalOnBeat', 'soundLoad',
  'soundSave', 'soundRename', 'soundDelete',
  'effectsOn', 'undoEdit',
  'hit', 'kitAdd', 'kitSound',
  'sessionOpen',
};

String _read(String name) =>
    File(p.join('test', 'fixtures', 'v2', '$name.json')).readAsStringSync();

void main() {
  group('the fixtures of version 2', () {
    test('are one file for each example', () {
      final files = {
        for (final file in Directory(
          p.join('test', 'fixtures', 'v2'),
        ).listSync())
          p.basenameWithoutExtension(file.path),
      };
      expect(files, {
        ...clientExamples.keys,
        ...serverExamples.keys,
        ...stateExamples.keys.map(stateFixture),
        ...bodyExamples.keys,
      });
    });

    test('hold every command', () {
      expect({for (final command in commandExamples) command.kind}, _kinds);
    });
  });

  group(CompanionCodec, () {
    for (final MapEntry(key: name, value: message) in clientExamples.entries) {
      test('reads and writes $name', () {
        final fixture = _read(name);
        expect(CompanionCodec.decodeClient(fixture), message);
        expect(jsonDecode(CompanionCodec.encode(message)), jsonDecode(fixture));
      });
    }

    for (final MapEntry(key: name, value: message) in serverExamples.entries) {
      test('reads and writes $name', () {
        final fixture = _read(name);
        expect(CompanionCodec.decodeServer(fixture), message);
        expect(jsonDecode(CompanionCodec.encode(message)), jsonDecode(fixture));
      });
    }

    for (final MapEntry(:key, :value) in stateExamples.entries) {
      test('reads and writes the state value $key', () {
        final fixture = CompanionCodec.decodeBody(_read(stateFixture(key)));
        expect(fixture['key'], key);
        final json = fixture['value']! as Map<String, Object?>;
        expect(StateValue.fromJson(key, json), value);
        expect(jsonDecode(CompanionCodec.encode(value)), json);
      });
    }

    for (final MapEntry(key: name, value: body) in bodyExamples.entries) {
      test('reads and writes the body $name', () {
        final fixture = _read(name);
        expect(decodeBody(name, fixture), body);
        expect(jsonDecode(CompanionCodec.encode(body)), jsonDecode(fixture));
      });
    }
  });
}
