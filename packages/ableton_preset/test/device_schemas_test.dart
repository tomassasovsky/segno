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
    ImpulseSchema(),
    const DrumSamplerSchema(),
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
        'InstrumentImpulse': 204,
        'DrumCell': 40,
        'OriginalSimpler': 230,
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

  group('Drum Sampler', () {
    test('reads its settings in their units', () {
      final read = const DrumSamplerSchema().read(
        _preset('DrumCell', [
          manual('Voice_Transpose', -5),
          manual('Voice_Filter_On', false),
          manual('Effect_Type', 8),
          manual('Effect_StretchFactor', 0.6),
          leaf('NotePitchBend', true),
        ]),
      );
      expect(read.values, {
        'Voice_Transpose': const IntegerValue(-5),
        'Voice_Filter_On': const SwitchValue(false),
        'Effect_Type': const IntegerValue(8),
        'Effect_StretchFactor': const NumberValue(1),
      });
      expect(read.clamped, ['Effect_StretchFactor']);
      expect(read.unmapped, ['NotePitchBend']);
      expect(read.missing, contains('Voice_Gain'));
    });

    test('its sample is a zone in its only slot', () {
      expect(drumSamplerZoneParameters.map((p) => p.name), ['Slot']);
      expect(
        drumSamplerSamples(
          _preset('DrumCell', [drumSamplerSample('Samples/Kick.wav')]),
        ),
        [
          {
            samplerZonePlace: const StoredValue('Samples/Kick.wav'),
            'Slot': const StoredValue('0'),
          },
        ],
      );
    });

    test("one with no sample, another device's preset, or a rack holds "
        'none', () {
      final sample = drumSamplerSample('Samples/Kick.wav');
      for (final none in [
        _preset('DrumCell', ['<UserSample><Value /></UserSample>']),
        _preset('Drift', [sample]),
        AbletonPresetReader.decode(
          gzipped(rackPreset('DrumCell')),
          name: 'Rack',
        ),
      ]) {
        expect(drumSamplerSamples(none), isEmpty);
      }
    });
  });

  group('Impulse', () {
    AbletonPreset impulse(List<String?> places) =>
        AbletonPresetReader.decode(gzipped(impulsePreset(places)), name: 'Kit');

    test("reads the globals and every slot's settings by slot", () {
      final read = ImpulseSchema().read(impulse(['Samples/Kick.wav']));
      expect(read.missing, isEmpty);
      expect(read.clamped, isEmpty);
      expect(read.values['GlobalVolume'], const NumberValue(-3));
      expect(read.values['LinkVoices7and8'], const SwitchValue(true));
      expect(read.values['StartTune.0'], const NumberValue(-3));
      expect(read.values['StartStretchType.1'], const SwitchValue(true));
      expect(read.values['FilterOn.2'], const SwitchValue(true));
      expect(read.values['FilterType.6'], const IntegerValue(6));
      expect(read.values['DecayDecay.7'], const NumberValue(407));
      expect(ImpulseSchema().parameters.take(5).map((p) => p.name), [
        'GlobalVolume',
        'GlobalTime',
        'GlobalPitch',
        'LinkVoices7and8',
        'StartStart.0',
      ]);
      expect(impulseSlotParameters, hasLength(25));
      expect(impulseZoneParameters.map((p) => p.name), [
        'Slot',
        'Start',
        'End',
      ]);
    });

    test('lists the samples its slots hold, as zones', () {
      final slots = impulseSamples(
        impulse(['Samples/Kick.wav', null, 'Samples/Snare.aif']),
      );
      expect(slots, [
        {
          samplerZonePlace: const StoredValue('Samples/Kick.wav'),
          'Slot': const StoredValue('0'),
          'Start': const StoredValue('0'),
          'End': const StoredValue('1000'),
        },
        {
          samplerZonePlace: const StoredValue('Samples/Snare.aif'),
          'Slot': const StoredValue('2'),
          'Start': const StoredValue('0'),
          'End': const StoredValue('1002'),
        },
      ]);
    });

    test("another device's preset, or a rack, holds no slot samples", () {
      expect(
        impulseSamples(
          AbletonPresetReader.decode(
            gzipped(
              samplerPreset('OriginalSimpler', [samplePart('Samples/A.wav')]),
            ),
            name: 'Keys',
          ),
        ),
        isEmpty,
      );
      expect(
        impulseSamples(
          AbletonPresetReader.decode(
            gzipped(rackPreset('InstrumentImpulse')),
            name: 'Rack',
          ),
        ),
        isEmpty,
      );
    });
  });
}
