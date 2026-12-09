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
