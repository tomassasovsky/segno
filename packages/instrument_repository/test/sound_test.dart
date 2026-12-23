import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';

import 'helpers/presets.dart';

void main() {
  Instrument instrument(Sound sound) =>
      Instrument(id: 'a', slot: 2, name: 'Bass', sound: sound);

  test('a patch keeps its stored shape, soundId and params', () {
    final patch = instrument(const PatchSound(id: 'pad', params: [1, 2, 3]));
    final json = patch.toJson();
    expect(json['soundId'], 'pad');
    expect(json['params'], [1, 2, 3]);
    expect(json.containsKey('ableton'), isFalse);
    expect(Instrument.fromJson(json), patch);
    expect(patch.soundId, 'pad');
    expect(patch.params, [1, 2, 3]);
  });

  test("a device's sound round-trips with its device, preset and values", () {
    final sound = driftSound();
    final ableton = instrument(sound);
    final json = ableton.toJson();
    expect(json.containsKey('soundId'), isFalse);
    expect(json['ableton'], {
      'device': 'Drift',
      'preset': 'Bass One',
      'values': sound.values,
    });
    expect(Instrument.fromJson(json), ableton);
    expect(ableton.soundId, isNull);
    expect(ableton.params, isEmpty);
  });

  test("a Wavetable sound keeps its tables' names, through an edit too", () {
    const sound = AbletonSound(
      device: 'InstrumentVector',
      presetName: 'Glass Pad',
      values: {'Voice_Global_Volume': 0.5},
      wavetables: ['Glass', ''],
    );
    final wavetable = instrument(sound);
    final json = wavetable.toJson();
    expect((json['ableton'] as Map)['wavetables'], ['Glass', '']);
    expect(Instrument.fromJson(json), wavetable);
    expect(sound.withValue('Voice_Global_Volume', 1).wavetables, ['Glass', '']);
  });

  test("a sample player's sound keeps its zones, through an edit too", () {
    const sound = AbletonSound(
      device: 'OriginalSimpler',
      presetName: 'Keys',
      values: {'VolumeAndPan/Volume': -6},
      zones: [
        SampleZone(place: 'Samples/Keys/A.wav', values: {'RootKey': 60}),
      ],
    );
    final simpler = instrument(sound);
    final json = simpler.toJson();
    expect((json['ableton'] as Map)['zones'], [
      {
        'place': 'Samples/Keys/A.wav',
        'values': {'RootKey': 60.0},
      },
    ]);
    expect(Instrument.fromJson(json), simpler);
    expect(sound.withValue('VolumeAndPan/Volume', 0).zones, sound.zones);
  });

  test('an edit changes one value and keeps the preset', () {
    final edited = driftSound().withValue('Filter_Frequency', 880);
    expect(edited.values['Filter_Frequency'], 880);
    expect(edited.presetName, 'Bass One');
    expect(edited, isNot(driftSound()));
  });

  test('a malformed device sound is refused', () {
    for (final bad in <Object?>[
      'Drift',
      {'device': 'Drift', 'preset': 'x'},
      {
        'device': 'Drift',
        'preset': 'x',
        'values': {'Lfo_Rate': 'fast'},
      },
      {'device': 1, 'preset': 'x', 'values': <String, Object>{}},
      {
        'device': 'InstrumentVector',
        'preset': 'x',
        'values': <String, Object>{},
        'wavetables': [1],
      },
      {
        'device': 'OriginalSimpler',
        'preset': 'x',
        'values': <String, Object>{},
        'zones': [1],
      },
      {
        'device': 'OriginalSimpler',
        'preset': 'x',
        'values': <String, Object>{},
        'zones': [
          {'place': 1, 'values': <String, Object>{}},
        ],
      },
      {
        'device': 'OriginalSimpler',
        'preset': 'x',
        'values': <String, Object>{},
        'zones': [
          {
            'place': 'Samples/a.wav',
            'values': {'RootKey': 'C3'},
          },
        ],
      },
    ]) {
      expect(
        () => Instrument.fromJson({
          'id': 'a',
          'slot': 0,
          'name': 'Bass',
          'ableton': bad,
        }),
        throwsFormatException,
        reason: '$bad',
      );
    }
  });
}
