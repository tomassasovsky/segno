import 'dart:io';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:segno_engine/segno_engine.dart' show InstrumentDevice;

import 'helpers/presets.dart';

/// The devices whose tables come from their schemas, with the place of some
/// of their parameters in the engine's order (`le_<device>_param`).
const Map<String, (InstrumentDevice, Map<String, int>)> _devices = {
  'Operator': (
    InstrumentDevice.operator,
    {
      'Operator.0/IsOn': 0,
      'Operator.0/Feedback': 16,
      'Operator.0/Envelope/AttackTime': 17,
      'Operator.0/UserHarmonics/Harmonics.0': 34,
      'Operator.1/IsOn': 98,
      'Globals/Algorithm': 392,
      'Lfo/LfoEnv/AttackTime': 420,
      'PitchEnv/PitchEnv/AttackTime': 439,
      'Filter/Frequency': 461,
      'Shaper/Type': 483,
      'MidiCtrl/MidiCtrl.2/ModConnections.1/Amount': 506,
    },
  ),
  'InstrumentMeld': (
    InstrumentDevice.meld,
    {
      'MeldVoice_EngineA_On': 0,
      'MeldVoice_EngineB_On': 60,
      'MeldVoice_Drive': 120,
      'Volume': 131,
      'ModulationConnections/MeldVoice_EngineA_Oscillator_Pitch_Detune'
              '/ModulationAmounts.0':
          132,
      'ModulationConnections/MeldVoice_EngineB_AmpModulation'
              '/ModulationAmounts.18':
          1081,
    },
  ),
  'UltraAnalog': (
    InstrumentDevice.analog,
    {
      'Polyphony': 0,
      'SignalChain1/OscillatorToggle': 37,
      'SignalChain1/Envelope.1/ExponentialSlope': 92,
      'SignalChain1/FilterToFilter2': 103,
      'SignalChain2/OscillatorToggle': 104,
      'SignalChain2/FilterControllee': 170,
    },
  ),
  'LoungeLizard': (
    InstrumentDevice.electric,
    {'Polyphony': 0, 'PickupModel': 26, 'DamperBalance': 32},
  ),
  'StringStudio': (
    InstrumentDevice.tension,
    {'Polyphony': 0, 'ExcitatorType': 32, 'BodySize': 92, 'SlideRange2': 106},
  ),
  'Collision': (
    InstrumentDevice.collision,
    {
      'Mallet/OnOff': 0,
      'Resonator1/OnOff': 25,
      'Resonator2/OnOff': 58,
      'ResonatorOrder': 91,
      'Lfo2/OnOff': 106,
      'Polyphony': 131,
      'MpeCC74Target2/Amount': 138,
    },
  ),
  'InstrumentVector': (
    InstrumentDevice.wavetable,
    {
      'Voice_Oscillator1_On': 0,
      'Voice_Oscillator2_On': 9,
      'Voice_SubOscillator_On': 18,
      'Voice_Filter1_On': 22,
      'Voice_Filter2_On': 31,
      'Voice_Modulators_TimeScale': 88,
      'HiQ': 99,
      'ModulationConnections/Voice_Oscillator1_Pitch_PitchModulation'
              '/ModulationAmounts.0':
          100,
      'ModulationConnections/Voice_Global_Glide/ModulationAmounts.12': 775,
    },
  ),
  'InstrumentImpulse': (
    InstrumentDevice.impulse,
    {
      'GlobalVolume': 0,
      'LinkVoices7and8': 3,
      'StartStart.0': 4,
      'FilterType.0': 15,
      'StartStart.1': 29,
      'VolumeMute.7': 203,
    },
  ),
  'DrumCell': (
    InstrumentDevice.drumSampler,
    {
      'Voice_Gain': 0,
      'Voice_Filter_On': 7,
      'Voice_Envelope_Mode': 15,
      'Volume': 18,
      'Effect_Type': 21,
      'Effect_StretchFactor': 22,
      'Effect_NoiseFrequency': 39,
    },
  ),
};

/// The engine's ranges by its device's name, one entry per parameter: the
/// list its own test checks its clamps against.
Map<String, List<({double min, double max, bool whole})>> _engineRanges() {
  final ranges = <String, List<({double min, double max, bool whole})>>{};
  final lines = File('../segno_engine/src/test/device_ranges.txt')
      .readAsLinesSync();
  for (final line in lines.where((l) => !l.startsWith('#'))) {
    final [name, first, last, min, max, whole] = line.split(' ');
    final device = ranges[name] ??= [];
    if (device.length != int.parse(first)) {
      throw FormatException('a range out of order', line);
    }
    for (var i = int.parse(first); i <= int.parse(last); i++) {
      device.add((
        min: double.parse(min),
        max: double.parse(max),
        whole: whole == '1',
      ));
    }
  }
  return ranges;
}

AbletonPreset _preset(String device, Map<String, String> stored) =>
    AbletonPresetReader.decode(devicePreset(device, stored), name: 'Test');

void main() {
  final engineRanges = _engineRanges();

  for (final MapEntry(key: device, value: (engine, places))
      in _devices.entries) {
    group(device, () {
      final table = abletonDevices[device]!;
      final names = [for (final range in table.parameters) range.name];

      test('names the engine parameters in their order, each over the '
          "engine's range", () {
        expect(table.engine, engine);
        expect(table.parameters, hasLength(engine.params));
        expect(names.toSet(), hasLength(names.length));
        for (final MapEntry(key: name, value: index) in places.entries) {
          expect(names.indexOf(name), index, reason: name);
        }
        final specs = {for (final s in table.schema.parameters) s.name: s};
        final ranges = engineRanges[engine.name]!;
        expect(ranges, hasLength(names.length));
        for (final (i, range) in table.parameters.indexed) {
          expect(range.min, closeTo(ranges[i].min, 1e-6), reason: range.name);
          expect(range.max, closeTo(ranges[i].max, 1e-6), reason: range.name);
          // A switch is 0 or 1 even where the engine takes what is between.
          if (specs[range.name] is! SwitchSpec) {
            expect(range.whole, ranges[i].whole, reason: range.name);
          }
        }
      });

      test('a preset plays its stored values', () {
        final stored = deviceStored(device);
        final sound = table.soundOf(_preset(device, stored))!;
        expect(sound.device, device);
        final sent = table.engineValues(sound)!;
        expect(sent, [
          for (final name in names)
            switch (stored[name]!) {
              'true' => 1.0,
              'false' => 0.0,
              final raw => double.parse(raw),
            },
        ]);
      });

      test('a preset missing a parameter does not play', () {
        final stored = deviceStored(device)..remove(places.keys.first);
        expect(table.soundOf(_preset(device, stored)), isNull);
      });
    });
  }

  for (final (device, name) in [
    ('InstrumentMeld', names(MeldSchema()).last),
    ('Operator', 'Operator.3/UserHarmonics/Harmonics.63'),
  ]) {
    test("$device's sound holds only the amounts that are not zero, and "
        'plays the rest as zero', () {
      final table = abletonDevices[device]!;
      final stored = deviceStored(device);
      for (final zero in table.sparse) {
        stored[zero] = '0';
      }
      stored[name] = '0.5';
      // One it does not store at all is zero too.
      stored.remove(table.sparse.first);
      final sound = table.soundOf(_preset(device, stored))!;
      expect(sound.values.keys.where(table.sparse.contains), [name]);
      final sent = table.engineValues(sound)!;
      for (final (i, range) in table.parameters.indexed) {
        if (table.sparse.contains(range.name)) {
          expect(sent[i], range.name == name ? 0.5 : 0, reason: range.name);
        }
      }
      // A name the device does not have still does not play.
      expect(table.engineValues(sound.withValue('Unknown', 1)), isNull);
      // An amount the schema cannot read is not taken for zero.
      stored[name] = 'loud';
      expect(table.soundOf(_preset(device, stored)), isNull);
    });
  }

  test("an Impulse preset's slot samples are its zones, and a slot whose "
      'sample settings are not numbers does not play', () {
    final table = abletonDevices['InstrumentImpulse']!;
    final stored = {
      ...deviceStored('InstrumentImpulse'),
      'TabSample.2/Value/SampleRef/FileRef/RelativePath': 'Samples/Kick.wav',
      'TabAlpha.2': '10',
      'TabOmega.2': '2000.5',
    };
    final sound = table.soundOf(_preset('InstrumentImpulse', stored))!;
    final zone = sound.zones.single;
    expect(zone.place, 'Samples/Kick.wav');
    expect(table.zoneValues(zone), [2, 10, 2000.5]);
    stored['TabOmega.2'] = 'end';
    expect(table.soundOf(_preset('InstrumentImpulse', stored)), isNull);
  });

  test("a Drum Sampler preset's sample is its zone", () {
    final table = abletonDevices['DrumCell']!;
    final stored = {
      ...deviceStored('DrumCell'),
      'UserSample/Value/SampleRef/FileRef/RelativePath': 'Samples/Kick.wav',
    };
    final zone = table.soundOf(_preset('DrumCell', stored))!.zones.single;
    expect(zone.place, 'Samples/Kick.wav');
    expect(table.zoneValues(zone), [0]);
  });

  test("a preset that uses Operator's older filters does not play", () {
    final table = abletonDevices['Operator']!;
    final stored = deviceStored('Operator')..['Globals/LegacyMode'] = 'false';
    expect(table.needsUnplayed(_preset('Operator', stored)), isFalse);
    expect(table.soundOf(_preset('Operator', stored)), isNotNull);
    stored['Globals/LegacyMode'] = 'true';
    expect(table.needsUnplayed(_preset('Operator', stored)), isTrue);
    expect(table.soundOf(_preset('Operator', stored)), isNull);
  });

  test('a Sampler preset plays its connections', () {
    final table = abletonDevices['MultiSampler']!;
    bool refused(Map<String, String> changes) => table.needsUnplayed(
      _preset('MultiSampler', {...deviceStored('MultiSampler'), ...changes}),
    );
    const key = 'KeyDst/ModConnections.0';
    const lfo = 'AuxLfos.0/Slot/Value/SimplerAuxLfo/ModDst/ModConnections.1';
    final selector = '${samplerModTargets.indexOf('sampleSelector')}';
    final time = '${samplerModTargets.indexOf('time')}';
    final volume = '${samplerModTargets.indexOf('volume')}';
    expect(refused(const {}), isFalse);
    expect(refused({'$key/Connection': volume}), isFalse);
    // the selector and Time from the key play
    expect(refused({'$key/Connection': selector}), isFalse);
    expect(refused({'$key/Connection': time}), isFalse);
    // the zone's region and loops
    for (final target in [
      'sampleOffset',
      'loopStart',
      'loopLength',
      'releaseLoop',
    ]) {
      expect(
        refused({'$key/Connection': '${samplerModTargets.indexOf(target)}'}),
        isFalse,
      );
    }
    // the older filters' Q, which the newer filters do not read
    expect(
      refused({'$key/Connection': '${samplerModTargets.indexOf('filterQ')}'}),
      isFalse,
    );
    // Time follows an LFO during the note
    expect(
      refused({'$lfo/Connection': time, 'AuxLfos.0/IsOn': 'true'}),
      isFalse,
    );
    // the selector from an LFO and from the auxiliary envelope
    expect(
      refused({'$lfo/Connection': selector, 'AuxLfos.0/IsOn': 'true'}),
      isFalse,
    );
    expect(
      refused({
        'AuxEnv/Slot/Value/SimplerAuxEnvelope/ModDst/ModConnections.0/Connection':
            selector,
        'AuxEnv/IsOn': 'true',
      }),
      isFalse,
    );
    // every wave of the oscillator plays
    expect(refused({'$samplerOsc/Type': '20'}), isFalse);
    // a zone whose loop is detuned
    bool zoneRefused(
      Map<String, String> part, {
      String device = 'MultiSampler',
    }) => abletonDevices[device]!.needsUnplayed(
      AbletonPreset(
        device: device,
        kind: PresetKind.device,
        name: 'Zones',
        folderPath: const [],
        values: {
          for (final e in deviceStored(device).entries)
            e.key: StoredValue(e.value),
        },
        unread: const [],
        sampleParts: [
          {for (final e in part.entries) e.key: StoredValue(e.value)},
        ],
      ),
    );
    // the zones play their loops' detune, Simpler's loop too
    expect(zoneRefused({'SustainLoop/Detune': '3'}), isFalse);
    expect(zoneRefused({'ReleaseLoop/Detune': '-2'}), isFalse);
    expect(
      zoneRefused({'SustainLoop/Detune': '3'}, device: 'OriginalSimpler'),
      isFalse,
    );
  });
}

/// [schema]'s parameter names.
List<String> names(DeviceSchema schema) => [
  for (final spec in schema.parameters) spec.name,
];
