import 'dart:math' as math;

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_effects.dart';
import 'package:instrument_repository/src/ableton_note_effects.dart';
import 'package:instrument_repository/src/ableton_racks.dart';
import 'package:segno_engine/segno_engine.dart'
    show
        InstrumentDevice,
        InstrumentEffect,
        kInstrumentEffectsMax,
        kRackChainsMax,
        kRackReturnsMax;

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
    // A soloed chain sounds though it is muted.
    expect(
      soundOf([
        reverb,
        rackChain([drift], soloed: true, mixer: const {'Speaker': 'false'}),
      ])!.effects,
      isEmpty,
    );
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
        'more effects side by side than a rack has returns',
        [
          rackChain([
            drift,
            chainRack(
              List.filled(kRackReturnsMax + 1, rackChain([effect('Delay')])),
              device: 'AudioEffectGroupDevice',
            ),
          ]),
        ],
      ),
      (
        'effects side by side of which none sounds',
        [
          rackChain([
            drift,
            chainRack([
              rackChain([], mixer: const {'Speaker': 'false'}),
            ], device: 'AudioEffectGroupDevice'),
          ]),
        ],
      ),
      (
        'note effects side by side',
        [
          rackChain([
            chainRack([
              rackChain([]),
              rackChain([]),
            ], device: 'MidiEffectGroupDevice'),
            drift,
          ]),
        ],
      ),
      (
        'note effects for some keys alone',
        [
          rackChain([
            chainRack([
              rackChain([], keys: (0, 64)),
            ], device: 'MidiEffectGroupDevice'),
            drift,
          ]),
        ],
      ),
      (
        'a place its sound goes that is not a return',
        [
          rackChain([drift], output: 'AudioOut/Main'),
        ],
      ),
      (
        'a return it does not have',
        [
          rackChain([drift], sends: [1]),
        ],
      ),
      (
        'more chains than a rack holds',
        List.filled(kRackChainsMax + 1, rackChain([drift])),
      ),
      (
        'no instrument',
        [
          rackChain([effect('Reverb')]),
        ],
      ),
      (
        'two instruments',
        [
          rackChain([drift, drift]),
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
    // A rack that is off, an audio effect rack, and a rack that was only named.
    final pad = rackChain([drift]);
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
          ], 'AudioEffectGroupDevice'),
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
      ('Roar', 'AudioSideChain/OnOff', 'false', 'true'),
      ('Roar', 'Feedback_FeedbackNoteSource', '0', '1'),
      ('Resonator', 'UseCurrentScale', 'false', 'true'),
      ('Vocoder', 'CarrierSource/Type', '0', '1'),
      ('Vocoder', 'CarrierSource/Type', '2', '3'),
    ]) {
      AbletonSound? having(String value) => soundOf([
        rackChain([
          drift,
          effect(device, {name: value}),
        ]),
      ]);
      expect(having(off)!.effects.single.device, device, reason: name);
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

  AbletonEffect mixer(double volume) => AbletonEffect(
    device: abletonChainMixer,
    values: {'On': 1, 'Volume': volume, 'Panorama': 0},
  );

  test('chains side by side keep the keys and velocities they play', () {
    final sound = soundOf([
      rackChain(
        [drift, effect('Reverb')],
        keys: (0, 59),
        zone: const {
          'KeyRange/CrossfadeMin': '0',
          'KeyRange/CrossfadeMax': '50',
          'VelocityRange/Min': '1',
          'VelocityRange/Max': '127',
          'VelocityRange/CrossfadeMin': '1',
          'VelocityRange/CrossfadeMax': '100',
        },
      ),
      rackChain(
        [
          chainRack([
            rackChain([drift], mixer: const {'Volume': '0.5'}),
            rackChain([drift]),
          ]),
          effect('Delay'),
        ],
        zone: const {'VelocityRange/Min': '64', 'VelocityRange/Max': '127'},
      ),
      // One with nothing to play is left out.
      rackChain([effect('Reverb')]),
    ])!;
    expect(sound.device, abletonInstrumentRack);
    expect(sound.presetName, 'Bass One');
    expect(sound.values, isEmpty);
    final [low, hard] = sound.chains;
    expect(low.sound.effects, [effectOf('Reverb')]);
    expect(low.pad, isNull);
    expect(low.keys, const ChainRange(high: 59, fadeHigh: 50));
    expect(low.velocities, const ChainRange(fadeHigh: 100));
    expect(hard.keys, const ChainRange());
    expect(hard.velocities, const ChainRange(low: 64, fadeLow: 64));
    expect(hard.sound.device, abletonInstrumentRack);
    expect(hard.sound.effects, [effectOf('Delay')]);
    expect(hard.sound.chains.first.sound.effects, [mixer(0.5)]);

    // The engine takes a rack before what it holds.
    final parts = rackPartsOf(sound)!;
    expect([for (final part in parts) part.rack], [null, null, 1, 1]);
    expect(
      [for (final part in parts) part.loaded()!.device],
      [
        InstrumentDevice.drift,
        InstrumentDevice.rack,
        InstrumentDevice.drift,
        InstrumentDevice.drift,
      ],
    );
    expect(parts.first.loaded()!.keys.fadeHigh, 50);
    expect(AbletonSound.fromJson(sound.toJson()), sound);
  });

  test('a chain playing some keys alone is still a rack', () {
    final sound = soundOf([
      rackChain([drift], keys: (36, 60)),
    ])!;
    expect(sound.chains.single.keys.low, 36);
  });

  test('the chain selector fades the chains it crosses', () {
    double? volume(String at) {
      final sound = soundOfRack(
        read(
          rackPreset(
            [
              rackChain([drift], selector: (10, 40), selectorFades: (20, 30)),
            ],
            'InstrumentGroupDevice',
            {'On': 'true', 'ChainSelector': at},
          ),
        ),
      );
      if (sound == null) return null;
      return sound.effects.firstOrNull?.values['Volume'] ?? 1;
    }

    expect(volume('9.9'), isNull);
    expect(volume('25'), 1);
    expect(volume('14.5'), closeTo(math.sin(math.pi / 4), 1e-12));
    expect(volume('35.5'), closeTo(math.sin(math.pi / 4), 1e-12));
    expect(volume('40.9'), greaterThan(0));
    expect(volume('41'), isNull);
  });

  test('a drum rack plays its pads through its returns', () {
    String to(int back) => 'AudioOut/RELATIVE/DeviceIn.PARENT.R$back,ChainIn';
    final sound = soundOfRack(
      read(
        rackPreset(
          [
            rackChain(
              [drift],
              zone: const {
                'ReceivingNote': '92',
                'SendingNote': '64',
                'ChokeGroup': '2',
              },
              output: to(0),
              sends: [null, 0.25, null],
            ),
            rackChain([drift], zone: const {'ReceivingNote': '90'}),
            rackChain(
              [drift],
              zone: const {'ReceivingNote': '0'},
              output: 'AudioOut/None',
            ),
          ],
          abletonDrumRack,
          const {'On': 'true'},
          [
            rackChain(
              [
                effect('Reverb'),
                effect('Delay', const {'On': 'false'}),
              ],
              mixer: const {'Volume': '0.5'},
              sends: [null, 1],
            ),
            rackChain([effect('Delay')], mixer: const {'Speaker': 'false'}),
            rackChain(const [], output: to(0)),
          ],
        ),
      ),
    )!;
    expect(sound.device, abletonDrumRack);
    final [kick, snare, all] = sound.chains;
    expect(kick.pad, const ChainPad(note: 36, plays: 64, choke: 2));
    expect(kick.output, 0);
    expect(kick.sends, [0, 0.25]);
    expect(snare.pad, const ChainPad(note: 38, plays: 60));
    expect(snare.output, isNull);
    expect(snare.sends, isEmpty);
    expect(all.pad, isNull);
    expect(sound.returns, [
      AbletonReturn(
        effects: [effectOf('Reverb'), mixer(0.5)],
        sends: const [0, 1],
      ),
      AbletonReturn(effects: [mixer(0)]),
      const AbletonReturn(output: 0),
    ]);
    final parts = rackPartsOf(sound)!;
    expect(parts, hasLength(6));
    expect(parts.first.loaded()!.pad!.note, 36);
    expect(parts[3].loaded()!.device, isNull);
    expect(AbletonSound.fromJson(sound.toJson()), sound);
  });

  test('a rack with a soloed return does not play', () {
    AbletonSound? rack({required bool soloed}) => soundOfRack(
      read(
        rackPreset(
          [
            rackChain([drift], sends: [1]),
          ],
          abletonDrumRack,
          const {'On': 'true'},
          [
            rackChain([effect('Reverb')], soloed: soloed),
          ],
        ),
      ),
    );
    expect(rack(soloed: false), isNotNull);
    expect(rack(soloed: true), isNull);
  });

  test('an effect rack of one chain plays in series', () {
    final sound = soundOf([
      rackChain([
        drift,
        chainRack([
          rackChain([effect('Delay')], mixer: const {'Volume': '0.5'}),
        ], device: 'AudioEffectGroupDevice'),
      ]),
    ])!;
    expect(sound.effects, [effectOf('Delay'), mixer(0.5)]);
  });

  String side(List<String> chains) =>
      chainRack(chains, device: 'AudioEffectGroupDevice');
  String pitch() => chainDevice('MidiPitcher', {
    for (final name in abletonNoteEffects['MidiPitcher']!.parameters) name: '1',
    for (final name in abletonNoteEffects['MidiPitcher']!.idle.keys) name: '0',
  });

  test('effects side by side each take the sound so far', () {
    final sound = soundOf([
      rackChain([
        pitch(),
        drift,
        effect('Saturator'),
        side([
          rackChain([effect('Delay')], mixer: const {'Volume': '0.5'}),
          rackChain([effect('Echo')], mixer: const {'Speaker': 'false'}),
          rackChain([effect('Vinyl')]),
        ]),
        effect('Reverb'),
      ]),
    ])!;
    expect(sound.device, abletonInstrumentRack);
    expect(sound.effects, [effectOf('Reverb')]);
    expect(sound.returns, [
      AbletonReturn(effects: [effectOf('Delay'), mixer(0.5)]),
      AbletonReturn(effects: [effectOf('Vinyl')]),
    ]);
    final AbletonChain(sound: played, :noteEffects, :output, :sends) =
        sound.chains.single;
    expect(played.device, 'Drift');
    expect(played.effects, [effectOf('Saturator')]);
    expect(noteEffects.single.device, 'MidiPitcher');
    expect(output, 0);
    expect(sends, [0, 1]);
  });

  test('effects side by side play one after another, beside the plain sound '
      'and within one another', () {
    final sound = soundOf([
      rackChain([
        drift,
        side([
          rackChain([]),
          rackChain([effect('Vinyl')]),
        ]),
        side([
          rackChain([]),
          rackChain([
            effect('Saturator'),
            side([
              rackChain([effect('Delay')]),
              rackChain([]),
            ]),
            effect('Reverb'),
          ]),
        ]),
      ]),
    ])!;
    // The one into 0, which plays into 1 itself and through 2.
    expect(sound.returns, [
      AbletonReturn(
        effects: [effectOf('Saturator')],
        output: 1,
        sends: const [0, 0, 1],
      ),
      AbletonReturn(effects: [effectOf('Reverb')]),
      AbletonReturn(effects: [effectOf('Delay')], output: 1),
    ]);
    expect(sound.chains.single.output, isNull);
    expect(sound.chains.single.sends, [1]);
    final first = sound.chains.single.sound;
    expect(first.returns, [
      AbletonReturn(effects: [effectOf('Vinyl')]),
    ]);
    expect(first.chains.single.output, isNull);
    expect(first.chains.single.sends, [1]);
    expect(first.chains.single.sound, driftSound());
    expect(rackPartsOf(sound), hasLength(6));
  });

  test('a return that plays into itself through effects side by side does '
      'not play', () {
    for (final (output, sends) in [
      ('AudioOut/RELATIVE/DeviceIn.PARENT.R0,ChainIn', const <double>[]),
      ('AudioOut/None', const [0.5]),
    ]) {
      for (final effects in [
        effect('Delay'),
        side([
          rackChain([effect('Delay')]),
          rackChain([effect('Vinyl')]),
        ]),
      ]) {
        final sound = soundOfRack(
          read(
            rackPreset(
              [
                rackChain([drift], sends: [1]),
              ],
              'InstrumentGroupDevice',
              const {'On': 'true'},
              [
                rackChain([effects], output: output, sends: sends),
              ],
            ),
          ),
        );
        expect(sound, isNull, reason: '$output $sends');
      }
    }
  });

  test("a return's effects side by side keep where it plays to", () {
    final sound = soundOfRack(
      read(
        rackPreset(
          [
            rackChain([drift], sends: [0.5, 1]),
          ],
          'InstrumentGroupDevice',
          const {'On': 'true'},
          [
            rackChain(
              [
                side([
                  rackChain([effect('Delay')]),
                  rackChain([effect('Vinyl')]),
                ]),
              ],
              sends: [0, 0.25],
            ),
            rackChain([effect('Reverb')]),
          ],
        ),
      ),
    )!;
    expect(sound.chains.single.sends, [0.5, 1]);
    expect(sound.returns, [
      const AbletonReturn(output: 2, sends: [0, 0, 0, 1]),
      AbletonReturn(effects: [effectOf('Reverb')]),
      AbletonReturn(effects: [effectOf('Delay')], sends: const [0, 0.25]),
      AbletonReturn(effects: [effectOf('Vinyl')], sends: const [0, 0.25]),
    ]);
    expect(rackPartsOf(sound), hasLength(5));
  });

  test('a rack of one chain of note effects plays in its place', () {
    final sound = soundOf([
      rackChain([
        chainRack([
          rackChain([pitch()]),
        ], device: 'MidiEffectGroupDevice'),
        drift,
      ]),
    ])!;
    expect(sound.chains.single.noteEffects.single.device, 'MidiPitcher');
  });

  test('takes only a rack whose every part this build plays', () {
    final reverb = effectOf('Reverb');
    AbletonSound rack({
      List<AbletonChain> chains = const [],
      List<AbletonReturn> returns = const [],
      List<AbletonEffect> effects = const [],
      Map<String, double> values = const {},
    }) => AbletonSound(
      device: abletonDrumRack,
      presetName: 'Kit',
      values: values,
      chains: chains,
      returns: returns,
      effects: effects,
    );
    AbletonChain playing(
      AbletonSound sound, {
      int? output,
      List<double> sends = const [],
      ChainRange keys = const ChainRange(),
    }) => AbletonChain(sound: sound, output: output, sends: sends, keys: keys);
    const back = AbletonReturn();
    final drift = driftSound();
    expect(rackPartsOf(rack(chains: [playing(drift)])), hasLength(1));
    const wrongEffect = AbletonEffect(device: 'Echo', values: {});
    for (final (why, wrong) in [
      ('values', rack(values: const {'On': 1})),
      ('its effects', rack(effects: const [wrongEffect])),
      ('more returns', rack(returns: List.filled(7, back))),
      (
        'a device it does not have',
        rack(
          chains: [
            playing(
              const AbletonSound(device: 'Other', presetName: '', values: {}),
            ),
          ],
        ),
      ),
      ('no such return', rack(chains: [playing(drift, output: 0)])),
      (
        'before the first return',
        rack(chains: [playing(drift, output: -1)], returns: const [back]),
      ),
      (
        'a send to none',
        rack(
          chains: [
            playing(drift, sends: const [1]),
          ],
        ),
      ),
      (
        'keys that are none',
        rack(chains: [playing(drift, keys: const ChainRange(low: 5))]),
      ),
      (
        'a wrong rack inside',
        rack(
          chains: [
            playing(rack(values: const {'On': 1})),
          ],
        ),
      ),
      (
        "a return's effect",
        rack(
          returns: const [
            AbletonReturn(effects: [wrongEffect]),
          ],
        ),
      ),
      ('a return into itself', rack(returns: const [AbletonReturn(output: 0)])),
      (
        'a return sending to itself',
        rack(
          returns: const [
            AbletonReturn(sends: [1]),
          ],
        ),
      ),
      (
        'a return into none',
        rack(returns: const [back, AbletonReturn(output: 2)]),
      ),
    ]) {
      expect(rackPartsOf(wrong), isNull, reason: why);
    }
    expect(
      rackPartsOf(
        rack(
          returns: [
            AbletonReturn(effects: [reverb], sends: const [0]),
          ],
        ),
      ),
      hasLength(1),
    );
  });

  test('refuses a malformed rack at decode', () {
    final sound = AbletonSound(
      device: abletonDrumRack,
      presetName: 'Kit',
      values: const {},
      chains: [
        AbletonChain(
          sound: driftSound(),
          noteEffects: const [
            AbletonEffect(device: 'MidiPitcher', values: {'Pitch': 12}),
          ],
          rests: const ChainRests(modulation: 0.5, pressure: 0, slide: 1),
          pad: const ChainPad(note: 36, plays: 60),
          velocities: const ChainRange(low: 3, fadeLow: 3),
          output: 0,
          sends: const [0.5],
        ),
      ],
      returns: [
        AbletonReturn(effects: [effectOf('Reverb')]),
      ],
    );
    final json = sound.toJson();
    expect(AbletonSound.fromJson(json), sound);
    expect(sound.withValue('On', 1).chains, sound.chains);
    expect(sound.withValue('On', 1).returns, sound.returns);
    final chain = (json['chains'] as List).single as Map<String, dynamic>;
    for (final edit in [
      {'sound': 1},
      {
        'pad': [36, 60],
      },
      {'pad': 36},
      {'noteEffects': 1},
      {'rests': 1},
      {
        'rests': {'slide': 1.5},
      },
      {
        'rests': {'pressure': 'full'},
      },
      {
        'keys': [0, 127, 0, 0.5],
      },
      {'output': 'main'},
      {'sends': 1},
      {
        'sends': [double.nan],
      },
    ]) {
      expect(
        () => AbletonSound.fromJson({
          ...json,
          'chains': [
            {...chain, ...edit},
          ],
        }),
        throwsFormatException,
        reason: '$edit',
      );
    }
    for (final part in ['chains', 'returns']) {
      expect(
        () => AbletonSound.fromJson({
          ...json,
          part: const [1],
        }),
        throwsFormatException,
      );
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
