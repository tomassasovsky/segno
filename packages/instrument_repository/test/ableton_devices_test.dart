import 'dart:io';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:segno_engine/segno_engine.dart'
    show InstrumentDevice, MockAudioEngine, OpenMidiCaptures, kSamplerZonesMax;

import 'helpers/presets.dart';
import 'helpers/warped_zone.dart';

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

  final names = [for (final range in drift.parameters) range.name];
  final zeros = List<double>.filled(drift.parameters.length, 0);
  final driftEditable = drift.editable(zeros);

  test('Drift lists one parameter per engine value, each one its schema '
      'types; the serial number is kept and not offered', () {
    expect(drift.engine, InstrumentDevice.drift);
    expect(drift.parameters, hasLength(InstrumentDevice.drift.params));
    expect(names.toSet(), hasLength(names.length));
    final schema = {for (final s in DriftSchema().parameters) s.name};
    expect(schema.containsAll(names), isTrue);
    expect(drift.fixed, {'Global_SerialNumber'});
    expect(
      driftEditable.map((p) => p.name),
      names.where((n) => n != 'Global_SerialNumber'),
    );
  });

  test("every Drift range is the engine's: its clamp table, in "
      '`le_drift_param` order', () {
    // The engine's table, read from its source: `[LE_DRIFT_X] = {default,
    // lo, hi, step}` per parameter, in enum order.
    final source = File('../segno_engine/src/core/drift_voice.c')
        .readAsStringSync();
    final rows = RegExp(
      r'\[LE_DRIFT_\w+\] = \{([^,]+), ([^,]+), ([^,]+), (\d)\}',
    ).allMatches(source).toList();
    double number(String text) =>
        double.parse(text.trim().replaceFirst(RegExp(r'f$'), ''));
    expect(rows, hasLength(drift.parameters.length));
    for (final (i, row) in rows.indexed) {
      final range = drift.parameters[i];
      expect(range.min, number(row[2]!), reason: range.name);
      expect(range.max, number(row[3]!), reason: range.name);
      expect(range.whole, row[4] == '1', reason: range.name);
    }
    // An editor's range is the engine's, and a choice has one option per
    // whole step.
    for (final p in driftEditable) {
      final range = drift.parameters.firstWhere((r) => r.name == p.name);
      expect((p.min, p.max), (range.min, range.max), reason: p.name);
      if (p.kind == AbletonParameterKind.choice) {
        expect(p.options, hasLength(p.max - p.min + 1), reason: p.name);
      }
      if (p.kind == AbletonParameterKind.toggle) {
        expect((p.min, p.max), (0, 1), reason: p.name);
      }
    }
    final bend = driftEditable.firstWhere(
      (p) => p.name == 'Global_PitchBendRange',
    );
    expect((bend.min, bend.max), (0, 12));
  });

  test("a preset's values are kept as written, and sent within the "
      "engine's ranges", () {
    final stored = driftStored()
      ..['Global_PitchBendRange'] = '48'
      ..['Global_SerialNumber'] = '-2147483648'
      ..['Oscillator1_Transpose'] = '-2.5';
    final sound = drift.soundOf(preset(stored))!;
    expect(sound.values['Global_PitchBendRange'], 48);
    expect(sound.values['Global_SerialNumber'], -2147483648);
    expect(sound.values['Oscillator1_Transpose'], -2.5);
    final sent = drift.engineValues(sound)!;
    expect(sent[names.indexOf('Global_PitchBendRange')], 12);
    expect(sent[names.indexOf('Global_SerialNumber')], 0);
    // Rounded half up, as the engine rounds.
    expect(sent[names.indexOf('Oscillator1_Transpose')], -2);
    // A value that is not a finite number does not play.
    expect(drift.soundOf(preset(driftStored()..['Lfo_Rate'] = 'NaN')), isNull);
  });

  test('a preset plays its stored values unconverted: switches as 0 and 1, '
      'choices as their stored index', () {
    final stored = driftStored()
      ..['Oscillator1_Type'] = '2'
      ..['Filter_Frequency'] = '440.0000061'
      ..['Mixer_OscillatorOn1'] = 'true'
      ..['Global_Legato'] = 'false';
    final sound = drift.soundOf(preset(stored))!;
    expect(sound.device, 'Drift');
    expect(sound.presetName, 'Bass One');
    expect(sound.values.keys, names);
    expect(sound.values['Oscillator1_Type'], 2);
    expect(sound.values['Filter_Frequency'], 440.0000061);
    expect(sound.values['Mixer_OscillatorOn1'], 1);
    expect(sound.values['Global_Legato'], 0);
    expect(drift.engineValues(sound), [
      for (final name in names) sound.values[name],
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

  group('a sample player', () {
    final simpler = abletonDevices['OriginalSimpler']!;
    final zoneNames = [for (final r in simpler.zoneParameters) r.name];

    /// Every parameter stored, a quarter up its range, but the parts a
    /// preset may never open.
    Map<String, String> stored([String device = 'OriginalSimpler']) => {
      for (final MapEntry(:key, :value) in deviceStored(device).entries)
        if (!samplerSlots.any((slot) => key.startsWith('$slot/'))) key: value,
      // kept as stored, so not among the editable parameters
      'Player/LoopModulators/IsModulated': 'false',
    };

    Map<String, StoredValue> zone({int root = 48}) => {
      for (final name in zoneNames) name: const StoredValue('1'),
      // a detuned loop does not play
      'SustainLoop/Detune': const StoredValue('0'),
      'ReleaseLoop/Detune': const StoredValue('0'),
      'RootKey': StoredValue('$root'),
      samplerZonePlace: const StoredValue('Samples/Keys/A.wav'),
      'SampleWarpProperties/IsWarped': const StoredValue('false'),
    };

    AbletonPreset sampler(
      Map<String, String> values,
      List<Map<String, StoredValue>> zones, {
      String device = 'OriginalSimpler',
    }) => AbletonPreset(
      device: device,
      kind: PresetKind.device,
      name: 'Keys',
      folderPath: const [],
      values: {for (final e in values.entries) e.key: StoredValue(e.value)},
      unread: const [],
      sampleParts: zones,
    );

    test('plays its zones, and the parts it never opened as they start', () {
      final sound = simpler.soundOf(sampler(stored(), [zone(), zone()]))!;
      expect(sound.zones, hasLength(2));
      expect(sound.zones.first.place, 'Samples/Keys/A.wav');
      expect(sound.zones.first.values['RootKey'], 48);
      expect(sound.zones.first.values.keys, zoneNames);
      expect(sound.values['$samplerFilter/Freq'], 22000);
      expect(sound.values['$samplerLfo/Smooth'], 0.5);
      expect(sound.values['$samplerPitchEnvelope/DecayTime'], 600);
      expect(sound.values['$samplerFilter/Envelope/SustainLevel'], 0.5);
      expect(sound.values['$samplerFilter/Res'], 0);
      expect(simpler.engineValues(sound), hasLength(simpler.parameters.length));
      expect(abletonDevices['MultiSampler']!.engine, InstrumentDevice.sampler);
    });

    test("Sampler's older filter types play as Simpler's that sound alike", () {
      final names = [for (final r in simpler.parameters) r.name];
      final at = names.indexOf('$samplerFilter/LegacyType');
      final multi = abletonDevices['MultiSampler']!;
      final sound = simpler.soundOf(sampler(stored(), [zone()]))!;
      for (final (option, played) in [(0, 0), (2, 1), (4, 5), (5, 0)]) {
        final typed = sound.withValue(
          '$samplerFilter/LegacyType',
          option.toDouble(),
        );
        expect(multi.engineValues(typed)![at], played);
        expect(simpler.engineValues(typed)![at], option);
      }
    });

    test("reads a zone's Link as a switch, and keeps the region's kind", () {
      for (final (raw, read) in [('true', 1.0), ('false', 0.0)]) {
        final sound = simpler.soundOf(
          sampler(stored(), [zone()..['Link'] = StoredValue(raw)]),
        )!;
        expect(sound.zones.single.values['Link'], read);
      }
      expect(
        simpler.soundOf(
          sampler(stored(), [zone()..['Link'] = const StoredValue('on')]),
        ),
        isNull,
      );
      expect(simpler.fixed, {'Player/LoopModulators/IsModulated'});
    });

    test("sends a zone's settings in the engine's order and ranges", () {
      final sound = simpler.soundOf(sampler(stored(), [zone(root: 200)]))!;
      final sent = simpler.zoneValues(sound.zones.single)!;
      expect(sent, hasLength(zoneNames.length));
      expect(sent[zoneNames.indexOf('RootKey')], 127);
      // a zone louder than its sample keeps its gain (+9.6 dB here)
      final loud = {...sound.zones.single.values, 'Volume': 3.0288};
      expect(
        simpler.zoneValues(
          SampleZone(place: 'Samples/a.wav', values: loud),
        )![zoneNames.indexOf('Volume')],
        3.0288,
      );
      expect(
        simpler.zoneValues(
          const SampleZone(place: 'Samples/a.wav', values: {'RootKey': 1}),
        ),
        isNull,
      );
      final nan = {...sound.zones.single.values, 'RootKey': double.nan};
      expect(
        simpler.zoneValues(SampleZone(place: 'Samples/a.wav', values: nan)),
        isNull,
      );
    });

    test('keeps how a warped zone follows the tempo, apart from what the '
        'engine takes as numbers', () {
      final warped = {...zone(), ...warpStored()};
      final forward = {...stored(), 'Player/Reverse': 'false'};
      final sound = simpler.soundOf(sampler(forward, [warped]))!;
      final values = sound.zones.single.values;
      expect(values['SampleWarpProperties/WarpMode'], 0);
      expect(
        values['SampleWarpProperties/WarpMarkers/WarpMarker.1/SecTime'],
        .5,
      );
      expect(
        simpler.zoneValues(sound.zones.single),
        simpler.zoneValues(
          simpler.soundOf(sampler(forward, [zone()]))!.zones.single,
        ),
      );
      // The engine does not stretch a sample it plays backward.
      expect(
        simpler.soundOf(
          sampler({...stored(), 'Player/Reverse': 'true'}, [warped]),
        ),
        isNull,
      );
      expect(
        simpler.soundOf(
          sampler({...stored(), 'Player/Reverse': 'true'}, [zone()]),
        ),
        isNotNull,
      );
    });

    test('Sampler does not play a warped zone', () {
      const device = 'MultiSampler';
      final values = {...stored(device), 'Player/Reverse': 'false'};
      AbletonSound? soundOf(Map<String, StoredValue> zone) =>
          abletonDevices[device]!.soundOf(
            sampler(values, [zone], device: device),
          );
      expect(soundOf(zone()), isNotNull);
      expect(soundOf({...zone(), ...warpStored()}), isNull);
    });

    test('does not play a zone it cannot read, a warped one it does not '
        'stretch, or slicing', () {
      expect(
        simpler.soundOf(sampler(stored(), [zone()..remove(samplerZonePlace)])),
        isNull,
      );
      expect(
        simpler.soundOf(sampler(stored(), [zone()..remove('RootKey')])),
        isNull,
      );
      expect(
        simpler.soundOf(
          sampler(stored(), [
            {...zone(), ...warpStored(mode: 4)},
          ]),
        ),
        isNull,
      );
      expect(
        simpler.soundOf(
          sampler({...stored(), 'Globals/PlaybackMode': '2'}, []),
        ),
        isNull,
      );
      // More zones than the sample player holds.
      final crowded = sampler(stored(), [
        for (var i = 0; i <= kSamplerZonesMax; i++) zone(),
      ]);
      expect(simpler.needsUnplayed(crowded), isTrue);
      expect(simpler.soundOf(crowded), isNull);
      // Another device keeps no zones.
      expect(
        drift
            .soundOf(
              AbletonPreset(
                device: 'Drift',
                kind: PresetKind.device,
                name: 'x',
                folderPath: const [],
                values: {
                  for (final e in driftStored().entries)
                    e.key: StoredValue(e.value),
                },
                unread: const [],
                sampleParts: [zone()],
              ),
            )!
            .zones,
        isEmpty,
      );
    });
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

  test("the repository offers the table's editable parameters", () {
    final repository = InstrumentRepository(
      engine: MockAudioEngine(),
      snapshots: const Stream.empty(),
      midiCaptures: OpenMidiCaptures(),
    );
    addTearDown(repository.dispose);
    expect(repository.parametersOfDevice('Drift'), driftEditable);
    expect(repository.parametersOfDevice('InstrumentUnknown'), isEmpty);
  });

  test("a parameter's default is the engine's for it, the fixed one's "
      'skipped', () {
    final engine = MockAudioEngine();
    final defaults = [
      for (final range in drift.parameters)
        settleIn(range, range.min + (range.max - range.min) * 0.75),
    ];
    engine.simulatedDeviceDefaults[InstrumentDevice.drift] = defaults;
    final repository = InstrumentRepository(
      engine: engine,
      snapshots: const Stream.empty(),
      midiCaptures: OpenMidiCaptures(),
    );
    addTearDown(repository.dispose);
    final listed = repository.parametersOfDevice('Drift');
    expect(listed, hasLength(drift.parameters.length - drift.fixed.length));
    for (final parameter in listed) {
      expect(
        parameter.defaultValue,
        defaults[names.indexOf(parameter.name)],
        reason: parameter.name,
      );
    }
  });

  test('a table made from a schema gives a named choice its options and the '
      'range over them', () {
    AbletonParameter type(AbletonDeviceTable table) => table
        .editable(List.filled(table.parameters.length, 0))
        .firstWhere((p) => p.name == 'Oscillator1_Type');
    final made = AbletonDeviceTable.ofSchema(
      engine: InstrumentDevice.drift,
      schema: DriftSchema(),
    );
    expect(type(made).max, 6);
    expect(type(made), type(drift));
  });

  test('a parameter settles a value within its range, whole when stepped', () {
    AbletonParameter named(String name) =>
        driftEditable.firstWhere((p) => p.name == name);
    final frequency = named('Filter_Frequency');
    expect(frequency.kind, AbletonParameterKind.number);
    expect(frequency.settle(5), 20);
    expect(frequency.settle(440.5), 440.5);
    final transpose = named('Oscillator1_Transpose');
    expect(transpose.kind, AbletonParameterKind.integer);
    expect(transpose.settle(1.6), 2);
    expect(transpose.settle(-1.5), -1);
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
