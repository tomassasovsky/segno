import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_effects.dart';
import 'package:instrument_repository/src/ableton_racks.dart';
import 'package:segno_engine/segno_engine.dart'
    show InstrumentEffect, kInstrumentEffectsMax;

import 'helpers/presets.dart';

/// Racks played as one instrument and its effects (SEG-109).
void main() {
  AbletonPreset read(List<int> bytes) =>
      AbletonPresetReader.decode(bytes, name: 'Bass One');

  AbletonSound? soundOf(List<String> chains) =>
      soundOfRack(read(rackPreset(chains)));

  final drift = chainDevice('Drift', driftStored());
  String effect(String device, [Map<String, String> over = const {}]) =>
      chainDevice(device, {...effectStored(device), ...over});

  test('lists as many parameters for each effect as the engine takes', () {
    for (final MapEntry(:key, :value) in abletonEffects.entries) {
      expect(value.parameters.length, value.engine.params, reason: key);
      expect(value.parameters.first, 'On', reason: key);
    }
    expect({
      for (final table in abletonEffects.values) table.engine,
    }, InstrumentEffect.values.toSet());
  });

  test('plays its instrument, then its effects in order', () {
    final sound = soundOf([
      rackChain([drift, effect('Saturator'), effect('Reverb')]),
    ])!;
    expect(sound.device, 'Drift');
    expect(sound.presetName, 'Bass One');
    expect(sound.values, driftSound().values);
    expect(sound.effects, [effectOf('Saturator'), effectOf('Reverb')]);
    expect(
      playsRack(
        read(
          rackPreset([
            rackChain([drift]),
          ]),
        ),
      ),
      isTrue,
    );
  });

  test("a chain's mixer plays after its devices when it was moved", () {
    AbletonEffect mixer(double volume, double pan) => AbletonEffect(
      device: abletonChainMixer,
      values: {'On': 1, 'Volume': volume, 'Panorama': pan},
    );
    final inner = chainRack([
      rackChain([drift, effect('Delay')], mixer: const {'Volume': '0.5'}),
    ]);
    final sound = soundOf([
      rackChain([inner, effect('Saturator')], mixer: const {'Panorama': '-1'}),
    ])!;
    expect(sound.effects, [
      effectOf('Delay'),
      mixer(0.5, 0),
      effectOf('Saturator'),
      mixer(1, -1),
    ]);
    expect(
      soundOf([
        rackChain([drift]),
      ])!.effects,
      isEmpty,
    );
    expect(
      soundOf([
        rackChain([drift], mixer: null),
      ])!.effects,
      isEmpty,
    );
    expect(
      soundOf([
        rackChain([drift], mixer: const {'Volume': 'loud'}),
      ]),
      isNull,
    );
  });

  test('leaves out what is off, a device it does not have included', () {
    final sound = soundOf([
      rackChain([
        chainDevice('MidiChord', const {'On': 'false'}),
        drift,
        effect('Saturator', const {'On': 'false'}),
        chainRack(
          [
            rackChain([effect('Delay')]),
          ],
          device: 'AudioEffectGroupDevice',
          stored: const {'On': 'false'},
        ),
        effect('Reverb'),
      ]),
    ])!;
    expect(sound.effects, [effectOf('Reverb')]);
  });

  test('plays the one chain that sounds: not a muted one, a soloed one '
      'alone, and one the chain selector reaches', () {
    final reverb = rackChain([drift, effect('Reverb')]);
    final muted = rackChain([drift], mixer: const {'Speaker': 'false'});
    expect(soundOf([muted, reverb])!.effects, [effectOf('Reverb')]);
    expect(
      soundOf([
        rackChain([drift]),
        rackChain([drift, effect('Delay')], soloed: true),
      ])!.effects,
      [effectOf('Delay')],
    );
    final selected = read(
      rackPreset(
        [
          reverb,
          rackChain([drift], selector: (1, 5)),
        ],
        'InstrumentGroupDevice',
        const {'On': 'true', 'ChainSelector': '3'},
      ),
    );
    expect(soundOfRack(selected)!.effects, isEmpty);
    // A soloed chain that does not sound lets no other one sound.
    final silent = rackChain([drift], soloed: true, selector: (5, 5));
    expect(
      soundOfRack(
        read(
          rackPreset(
            [reverb, silent],
            'InstrumentGroupDevice',
            const {'On': 'true', 'ChainSelector': '0'},
          ),
        ),
      ),
      isNull,
    );
  });

  test('does not play a rack this build cannot', () {
    for (final (why, chains) in [
      ('no chain', <String>[]),
      (
        'no instrument',
        [
          rackChain([effect('Reverb')]),
        ],
      ),
      (
        'two chains',
        [
          rackChain([drift]),
          rackChain([drift]),
        ],
      ),
      (
        'two instruments',
        [
          rackChain([drift, drift]),
        ],
      ),
      (
        'some keys only',
        [
          rackChain([drift], keys: (36, 60)),
        ],
      ),
      (
        'an effect it does not have',
        [
          rackChain([
            drift,
            chainDevice('Echo', const {'On': 'true'}),
          ]),
        ],
      ),
      (
        'an effect missing a value',
        [
          rackChain([
            drift,
            chainDevice('Reverb', effectStored('Reverb')..remove('DecayTime')),
          ]),
        ],
      ),
      (
        'an instrument missing a value',
        [
          rackChain([chainDevice('Drift', driftStored()..remove('Lfo_Rate'))]),
        ],
      ),
      (
        'more effects than a slot holds',
        [
          rackChain([
            drift,
            for (var i = 0; i <= kInstrumentEffectsMax; i++) effect('Reverb'),
          ]),
        ],
      ),
    ]) {
      expect(soundOf(chains), isNull, reason: why);
    }
    // A rack inside whose one pad plays one key, a rack that is off, a drum
    // rack, and a rack that was only named.
    final pad = rackChain([drift]);
    expect(
      soundOf([
        rackChain([
          chainRack([pad], device: 'DrumGroupDevice'),
        ]),
      ]),
      isNull,
    );
    expect(
      soundOfRack(
        read(rackPreset([pad], 'InstrumentGroupDevice', const {'On': 'false'})),
      ),
      isNull,
    );
    expect(
      soundOfRack(
        read(
          rackPreset([
            rackChain([drift]),
          ], 'DrumGroupDevice'),
        ),
      ),
      isNull,
    );
    expect(
      soundOfRack(
        AbletonPresetReader.decode(
          rackPreset([
            rackChain([drift]),
          ]),
          name: 'Named',
          rackContents: false,
        ),
      ),
      isNull,
    );
  });

  test('a Hybrid Reverb names the files of its response', () {
    final [left, right] = hybridResponsePlaces;
    List<String> samples(Map<String, String> places) => soundOf([
      rackChain([drift, effect('Hybrid', places)]),
    ])!.effects.single.samples;
    expect(samples(const {}), isEmpty);
    expect(samples({left: 'Samples/L.wav'}), ['Samples/L.wav']);
    expect(samples({left: 'Samples/L.wav', right: 'Samples/R.wav'}), [
      'Samples/L.wav',
      'Samples/R.wav',
    ]);
  });

  test('leaves out an effect set to what the engine does not play', () {
    for (final (device, name, off, on) in [
      ('Compressor2', 'SideChain/OnOff', 'false', 'true'),
      ('Compressor2', 'Live8LegacyMode', 'false', 'true'),
      ('GlueCompressor', 'SideChain/OnOff', 'false', 'true'),
      ('Shifter', 'Global_PitchMode', '0', '1'),
      ('AutoFilter2', 'HiQuality', 'false', 'true'),
      ('AutoFilter2', 'SideChain/OnOff', 'false', 'true'),
      ('AutoFilter', 'LegacyMode', 'false', 'true'),
      ('AutoFilter', 'SideChain/OnOff', 'false', 'true'),
      ('MultibandDynamics', 'SideListen', 'false', 'true'),
      ('MultibandDynamics', 'SideChain/OnOff', 'false', 'true'),
    ]) {
      AbletonSound? having(String value) => soundOf([
        rackChain([
          drift,
          effect(device, {name: value}),
        ]),
      ]);
      expect(having(off)!.effects, [effectOf(device)], reason: name);
      expect(having(on), isNull, reason: name);
    }
  });

  test('takes only exactly the effects this build plays', () {
    final reverb = effectOf('Reverb');
    expect(engineEffects([reverb])!.single.effect, InstrumentEffect.reverb);
    expect(engineEffects([reverb])!.single.isComplete, isTrue);
    for (final wrong in [
      const AbletonEffect(device: 'Echo', values: {}),
      AbletonEffect(
        device: 'Reverb',
        values: {...reverb.values}..remove('DecayTime'),
      ),
      AbletonEffect(
        device: 'Reverb',
        values: {...reverb.values, 'Other': 1}..remove('DecayTime'),
      ),
      AbletonEffect(
        device: 'Reverb',
        values: {...reverb.values, 'DecayTime': double.nan},
      ),
    ]) {
      expect(engineEffects([wrong]), isNull);
    }
  });

  test("a rack's sound keeps its effects, through an edit too", () {
    final sound = soundOf([
      rackChain([drift, effect('Saturator')]),
    ])!;
    expect(AbletonSound.fromJson(sound.toJson()), sound);
    expect(sound.withValue('Lfo_Rate', 1).effects, sound.effects);
    final hall = soundOf([
      rackChain([
        drift,
        effect('Hybrid', {hybridResponsePlaces.first: 'Samples/L.wav'}),
      ]),
    ])!;
    expect(AbletonSound.fromJson(hall.toJson()), hall);
    Map<String, dynamic> stored(Object? effects) => {
      ...sound.toJson(),
      'effects': effects,
    };
    for (final wrong in <Object>[
      'Saturator',
      [1],
      [
        {'device': 'Saturator'},
      ],
      [
        {
          'device': 'Saturator',
          'values': {'On': 'yes'},
        },
      ],
      for (final samples in <Object>[
        'Samples/L.wav',
        [1],
      ])
        [
          {
            'device': 'Hybrid',
            'values': {'On': 1.0},
            'samples': samples,
          },
        ],
    ]) {
      expect(() => AbletonSound.fromJson(stored(wrong)), throwsFormatException);
    }
  });
}
