import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:segno_engine/segno_engine.dart' show InstrumentDevice;

import 'helpers/presets.dart';

void main() {
  final drift = abletonDevices['Drift']!;

  AbletonPreset preset(
    Map<String, String> stored, {
    String device = 'Drift',
    PresetKind kind = PresetKind.device,
  }) => AbletonPreset(
    device: device,
    kind: kind,
    name: 'Bass One',
    folderPath: const ['Bass'],
    values: {for (final e in stored.entries) e.key: StoredValue(e.value)},
    unread: const [],
  );

  test('Drift lists one parameter per engine value, each one its schema '
      'types', () {
    expect(drift.engine, InstrumentDevice.drift);
    expect(drift.parameters, hasLength(InstrumentDevice.drift.params));
    expect(drift.parameters.toSet(), hasLength(drift.parameters.length));
    final schema = {for (final s in DriftSchema().parameters) s.name};
    expect(schema.containsAll(drift.parameters), isTrue);
    expect(drift.editable.map((p) => p.name), drift.parameters);
  });

  test('a preset plays its stored values unconverted: switches as 0 and 1, '
      'choices as their stored index', () {
    final stored = driftStored()
      ..['Oscillator1_Type'] = '2'
      ..['Filter_Frequency'] = '19.9999981'
      ..['Mixer_OscillatorOn1'] = 'true'
      ..['Global_Legato'] = 'false';
    final sound = drift.soundOf(preset(stored))!;
    expect(sound.device, 'Drift');
    expect(sound.presetName, 'Bass One');
    expect(sound.values.keys, drift.parameters);
    expect(sound.values['Oscillator1_Type'], 2);
    expect(sound.values['Filter_Frequency'], 19.9999981);
    expect(sound.values['Mixer_OscillatorOn1'], 1);
    expect(sound.values['Global_Legato'], 0);
    expect(drift.engineValues(sound), [
      for (final name in drift.parameters) sound.values[name],
    ]);
  });

  test('a preset missing a parameter, or storing one the schema cannot read, '
      'a rack and another device do not play', () {
    expect(drift.soundOf(preset(driftStored()..remove('Lfo_Rate'))), isNull);
    expect(drift.soundOf(preset(driftStored()..['Filter_Type'] = '9')), isNull);
    expect(drift.soundOf(preset(driftStored(), kind: PresetKind.rack)), isNull);
    expect(drift.soundOf(preset(driftStored(), device: 'Operator')), isNull);
    // A parameter Segno does not play is left out of the sound.
    final extra = drift.soundOf(
      preset(driftStored()..['Global_NotePitchBend'] = 'true'),
    )!;
    expect(extra.values.containsKey('Global_NotePitchBend'), isFalse);
  });

  test('values that are not exactly the device parameters do not play', () {
    final sound = driftSound();
    expect(drift.engineValues(sound), isNotNull);
    expect(
      drift.engineValues(
        AbletonSound(
          device: 'Drift',
          presetName: 'x',
          values: {...sound.values}..remove('Lfo_Rate'),
        ),
      ),
      isNull,
    );
    expect(drift.engineValues(sound.withValue('Unknown', 1)), isNull);
  });

  test('a parameter settles a value within its range, whole when stepped', () {
    AbletonParameter named(String name) =>
        drift.editable.firstWhere((p) => p.name == name);
    final frequency = named('Filter_Frequency');
    expect(frequency.kind, AbletonParameterKind.number);
    expect(frequency.settle(5), 20);
    expect(frequency.settle(440.5), 440.5);
    final transpose = named('Oscillator1_Transpose');
    expect(transpose.kind, AbletonParameterKind.integer);
    expect(transpose.settle(1.6), 2);
    expect(transpose.settle(9), 3);
    final type = named('Oscillator1_Type');
    expect(type.kind, AbletonParameterKind.choice);
    expect(type.options, hasLength(7));
    expect(type.settle(7), 6);
    final on = named('Mixer_OscillatorOn1');
    expect(on.kind, AbletonParameterKind.toggle);
    expect(on.settle(0.7), 1);
  });
}
