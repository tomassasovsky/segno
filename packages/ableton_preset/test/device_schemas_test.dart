// Markup is split across adjacent strings where no comma belongs.
// ignore_for_file: no_adjacent_strings_in_list

import 'package:ableton_preset/ableton_preset.dart';
import 'package:test/test.dart';

import 'helpers/fixtures.dart';

AbletonPreset _preset(String device, Iterable<String> parameters) =>
    AbletonPresetReader.decode(
      gzipped(devicePreset(device, parameters)),
      name: 'Test',
    );

void main() {
  final schemas = <DeviceSchema>[
    OperatorSchema(),
    MeldSchema(),
    AnalogSchema(),
    ElectricSchema(),
    TensionSchema(),
    CollisionSchema(),
    WavetableSchema(),
    SamplerSchema('OriginalSimpler'),
  ];

  test('each device lists its own parameters once', () {
    expect(
      {for (final s in schemas) s.device: s.parameters.length},
      {
        'Operator': 507,
        'InstrumentMeld': 1082,
        'UltraAnalog': 171,
        'LoungeLizard': 33,
        'StringStudio': 107,
        'Collision': 139,
        'InstrumentVector': 776,
        'OriginalSimpler': 229,
      },
    );
    for (final schema in schemas) {
      expect(
        {for (final p in schema.parameters) p.name},
        hasLength(schema.parameters.length),
        reason: schema.device,
      );
    }
  });

  test("Simpler and Sampler share one schema, and a zone's settings are "
      'numbers and one switch', () {
    expect(
      SamplerSchema('MultiSampler').parameters.map((p) => p.name),
      SamplerSchema('OriginalSimpler').parameters.map((p) => p.name),
    );
    expect(samplerZoneParameters, hasLength(30));
    expect(
      samplerZoneParameters.map((p) => p.name),
      containsAll(['RootKey', 'SustainLoop/Mode', 'ReleaseLoop/Crossfade']),
    );
    expect(samplerZoneParameters.whereType<SwitchSpec>().map((p) => p.name), [
      'Link',
    ]);
  });

  test("Operator reads an operator's nested values in their units", () {
    final read = OperatorSchema().read(
      _preset('Operator', [
        '<Operator.2>${manual('IsOn', false)}<Tune>${manual('Coarse', 7)}'
            '${manual('FixedFrequency', 1500.5)}</Tune><Envelope>'
            '${manual('DecayTime', 70000)}</Envelope></Operator.2>',
        '<PitchEnv><PitchEnv>${manual('SustainLevel', -12)}</PitchEnv>'
            '</PitchEnv>',
        leaf('Extra', 1),
      ]),
    );
    expect(read.values, {
      'Operator.2/IsOn': const SwitchValue(false),
      'Operator.2/Tune/Coarse': const IntegerValue(7),
      'Operator.2/Tune/FixedFrequency': const NumberValue(1500.5),
      'Operator.2/Envelope/DecayTime': const NumberValue(60000),
      'PitchEnv/PitchEnv/SustainLevel': const NumberValue(-12),
    });
    expect(read.clamped, ['Operator.2/Envelope/DecayTime']);
    expect(read.unmapped, ['Extra']);
    expect(read.missing, contains('Operator.0/IsOn'));
  });

  test('an unnamed choice is read by index, and one out of range is not', () {
    const spec = IndexSpec('Type', 3);
    ParameterRead? read(String raw) => spec.read(StoredValue(raw));
    expect(read('2'), (value: const IntegerValue(2), clamped: false));
    expect(read('2.0')!.value, const IntegerValue(2));
    for (final raw in ['3', '-1', '1.5', 'NaN', 'true', '']) {
      expect(read(raw), isNull, reason: raw);
    }
  });
}
