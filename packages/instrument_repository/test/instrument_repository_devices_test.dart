import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:instrument_repository/src/sample_warp.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;
import 'package:segno_engine/segno_engine.dart' as le show EngineResult;

import 'helpers/presets.dart';
import 'helpers/warped_zone.dart';

/// An engine that answers [refusal] to a rack that holds anything, and has
/// [room] bytes left for samples and impulse responses.
class _RefusingEngine extends MockAudioEngine {
  le.EngineResult? refusal;
  int room = 1 << 40;

  /// Whether the samples that the slots hold take from [room].
  bool sharesRoom = false;

  /// How often it was asked whether a sound fits.
  int asked = 0;

  @override
  bool instrumentSoundFits(int bytes) {
    asked++;
    final held = [
      for (var slot = 0; slot < kMaxInstruments; slot++)
        for (final zone in simulatedSampleZones(slot))
          (zone.int16 ?? zone.float32!).lengthInBytes,
    ].fold(0, (sum, bytes) => sum + bytes);
    return bytes <= room - (sharesRoom ? held : 0);
  }

  /// Whether samples are refused although they fit.
  bool refuseSamples = false;

  @override
  le.EngineResult setInstrumentSamples({
    required int slot,
    required List<InstrumentSampleZone> zones,
  }) {
    final result = super.setInstrumentSamples(slot: slot, zones: zones);
    return refuseSamples && zones.isNotEmpty
        ? le.EngineResult.capacity
        : result;
  }

  @override
  le.EngineResult setInstrumentEffects({
    required int slot,
    required List<InstrumentEffectValues> effects,
  }) {
    if (refusal == le.EngineResult.notRunning && effects.isNotEmpty) {
      return refusal!;
    }
    if (instrumentEffectsBytes(effects) <= room) {
      return super.setInstrumentEffects(slot: slot, effects: effects);
    }
    super.setInstrumentEffects(slot: slot, effects: const []);
    return le.EngineResult.capacity;
  }

  @override
  le.EngineResult setInstrumentRack({
    required int slot,
    required List<InstrumentRackChain> chains,
  }) => switch (refusal) {
    final refusal? when chains.isNotEmpty => refusal,
    _ => super.setInstrumentRack(slot: slot, chains: chains),
  };
}

/// Instruments that play a Live device's sound (SEG-109).
void main() {
  late _RefusingEngine engine;
  late StreamController<EngineSnapshot> snapshots;
  late InstrumentRepository repository;

  setUp(() {
    engine = _RefusingEngine()..start(MockAudioEngine().defaultConfig);
    snapshots = StreamController<EngineSnapshot>();
    repository = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: OpenMidiCaptures(),
    );
  });

  tearDown(() async {
    await repository.dispose();
    await snapshots.close();
  });

  Future<void> pump() async {
    snapshots.add(engine.snapshot());
    await Future<void>.delayed(Duration.zero);
  }

  InstrumentsWorkingCopy copyOf(Sound sound) => InstrumentsWorkingCopy(
    instruments: [Instrument(id: 'a', slot: 2, name: 'Bass', sound: sound)],
  );

  List<double> engineOrder(AbletonSound sound) => [
    for (final name in driftEngineNames) sound.values[name]!,
  ];

  /// The device calls since the last look.
  List<String> deviceCalls() {
    final calls = engine.instrumentCalls
        .where(
          (c) => c.startsWith('setInstrument') && c != 'setInstrumentRoutes',
        )
        .toList();
    engine.instrumentCalls.clear();
    return calls;
  }

  test('a preset loads whole: the device and every parameter, in the '
      "engine's order", () async {
    final sound = driftSound();
    expect(repository.plays(sound), isTrue);
    await pump(); // the first epoch: every slot is sent, empty
    deviceCalls();
    expect(repository.apply(copyOf(sound)), EngineResult.ok);
    expect(engine.simulatedDevice(2), InstrumentDevice.drift);
    expect(engine.simulatedDeviceValues(2), engineOrder(sound));
    expect(deviceCalls(), ['setInstrumentDevice']);
    expect(repository.state.unavailable, isEmpty);
  });

  test(
    'an edit sends that one parameter, and its commit sends nothing more',
    () async {
      final sound = driftSound();
      repository.apply(copyOf(sound));
      await pump();
      deviceCalls();

      expect(
        repository.setDeviceParamDraft('a', 'Filter_Frequency', 880),
        EngineResult.ok,
      );
      expect(deviceCalls(), ['setInstrumentDeviceParam']);
      final at = driftEngineNames.indexOf('Filter_Frequency');
      expect(engine.simulatedDeviceValues(2)[at], 880);
      expect(
        repository.state.deviceDrafts['a']!.values['Filter_Frequency'],
        880,
      );

      // A stepped parameter takes a whole value within its range.
      repository.setDeviceParamDraft('a', 'Oscillator1_Transpose', 7.4);
      expect(
        repository.state.deviceDrafts['a']!.values['Oscillator1_Transpose'],
        3,
      );
      deviceCalls();

      repository.apply(copyOf(repository.state.deviceDrafts['a']!));
      await pump();
      expect(deviceCalls(), isEmpty);
      expect(repository.state.deviceDrafts, isEmpty);
    },
  );

  test('a sound under another name plays the same', () {
    final sound = driftSound();
    final named = sound.named('Another');
    expect(named.presetName, 'Another');
    expect(named.named(sound.presetName), sound);
  });

  test('several parameters drafted together are sent together', () async {
    final sound = driftSound();
    repository.apply(copyOf(sound));
    await pump();
    deviceCalls();
    expect(
      repository.setDeviceParamDrafts('a', {
        'Filter_Frequency': 880,
        'Lfo_Rate': 9,
      }),
      EngineResult.ok,
    );
    expect(deviceCalls(), ['setInstrumentDeviceParams']);
    final drafted = sound.withValues({'Filter_Frequency': 880, 'Lfo_Rate': 9});
    expect(engine.simulatedDeviceValues(2), engineOrder(drafted));

    // One bad value refuses them all.
    for (final bad in [
      {'Lfo_Rate': 5.0, 'Unknown': 1.0},
      {'Lfo_Rate': 5.0, 'Filter_Frequency': double.nan},
    ]) {
      expect(repository.setDeviceParamDrafts('a', bad), EngineResult.invalid);
    }
    expect(repository.state.deviceDrafts['a'], drafted);
    expect(deviceCalls(), isEmpty);
  });

  test('discarding a draft sends the saved value back', () async {
    final sound = driftSound();
    repository.apply(copyOf(sound));
    await pump();
    repository.setDeviceParamDraft('a', 'Lfo_Rate', 9);
    deviceCalls();
    repository.discardDraft('a');
    expect(deviceCalls(), ['setInstrumentDeviceParam']);
    expect(engine.simulatedDeviceValues(2), engineOrder(sound));
  });

  test('another preset loads whole again; a patch ends the device', () async {
    repository.apply(copyOf(driftSound()));
    await pump();
    deviceCalls();
    final other = driftSound(preset: 'Pad Two', shift: 0.25);
    repository.apply(copyOf(other));
    expect(deviceCalls(), ['setInstrumentDevice']);
    expect(engine.simulatedDeviceValues(2), engineOrder(other));

    repository.apply(copyOf(const PatchSound(id: 'pad', params: [42, 60, 72])));
    expect(deviceCalls(), ['setInstrument']);
    expect(engine.simulatedDevice(2), isNull);
    expect(engine.snapshot().instruments.patches[2], 6);
  });

  test('two presets with one name are two sounds: a saved change loads '
      'whole, and only a draft sends single values', () async {
    final first = driftSound(preset: 'Init');
    repository.apply(copyOf(first));
    await pump();
    deviceCalls();
    // Another preset called Init, from another folder or drive.
    final second = driftSound(preset: 'Init', shift: 0.25);
    repository.apply(copyOf(second));
    expect(deviceCalls(), ['setInstrumentDevice']);
    expect(engine.simulatedDeviceValues(2), engineOrder(second));
    // A saved value changed by a write (a recall, another owner): whole.
    repository.apply(copyOf(second.withValue('Lfo_Rate', 9)));
    expect(deviceCalls(), ['setInstrumentDevice']);
    // A draft of that saved sound: one value.
    repository.setDeviceParamDraft('a', 'Lfo_Rate', 12);
    expect(deviceCalls(), ['setInstrumentDeviceParam']);
  });

  test(
    'a value outside its range is kept as written and sent within it',
    () async {
      await pump();
      deviceCalls();
      final sound = driftSound().withValue('Global_PitchBendRange', 48);
      repository.apply(copyOf(sound));
      final stored = jsonDecode(jsonEncode(copyOf(sound).toJson()));
      expect(
        (((stored as Map)['instruments'] as List).single as Map)['ableton'],
        containsPair('values', containsPair('Global_PitchBendRange', 48)),
      );
      expect(
        engine.simulatedDeviceValues(2)[driftEngineNames.indexOf(
          'Global_PitchBendRange',
        )],
        12,
      );
    },
  );

  test('Listen previews a device sound on a patch instrument, whole, and '
      'Cancel sends the patch back', () async {
    const pad = PatchSound(id: 'pad', params: [42, 60, 72]);
    final sound = driftSound();
    repository.apply(copyOf(pad));
    await pump();
    deviceCalls();
    expect(repository.listen('a', sound), EngineResult.ok);
    expect(repository.state.auditions, {'a': sound});
    expect(deviceCalls(), ['setInstrumentDevice']);
    expect(engine.simulatedDeviceValues(2), engineOrder(sound));
    // A device draft is never taken on an audition.
    expect(
      repository.setDeviceParamDraft('a', 'Lfo_Rate', 9),
      EngineResult.invalid,
    );
    repository.cancelAudition('a');
    expect(engine.simulatedDevice(2), isNull);
    expect(engine.simulatedParams(2), [42, 60, 72]);
  });

  test('Listen refuses a device sound this build cannot play', () async {
    repository.apply(copyOf(const PatchSound(id: 'pad', params: [1, 2, 3])));
    const unknown = AbletonSound(
      device: 'InstrumentUnknown',
      presetName: 'Glass',
      values: {'Volume': 0.5},
    );
    expect(repository.listen('a', unknown), EngineResult.invalid);
    expect(repository.auditionNew(unknown), isNull);
  });

  test('a new instrument audition plays a device sound in the first free '
      'slot, and its notes reach it', () async {
    await pump();
    deviceCalls();
    final sound = driftSound();
    expect(repository.auditionNew(sound), 0);
    expect(engine.simulatedDevice(0), InstrumentDevice.drift);
    expect(engine.simulatedDeviceValues(0), engineOrder(sound));
    expect(
      repository.notes.press(InstrumentRepository.newAuditionId, [60]),
      isNotNull,
    );
    repository.discardNewAudition();
    expect(engine.simulatedDevice(0), isNull);
  });

  test('an audition drops a device draft, and none is taken while it '
      'plays', () async {
    final sound = driftSound();
    repository.apply(copyOf(sound));
    await pump();
    repository.setDeviceParamDraft('a', 'Lfo_Rate', 9);
    expect(
      repository.listen(
        'a',
        PatchSound(id: 'pad', params: repository.soundDefaults('pad')!),
      ),
      EngineResult.ok,
    );
    expect(repository.state.deviceDrafts, isEmpty);
    expect(
      repository.setDeviceParamDraft('a', 'Lfo_Rate', 9),
      EngineResult.invalid,
    );
    repository.cancelAudition('a');
    await pump();
    expect(repository.state.deviceDrafts, isEmpty);
    expect(engine.simulatedDevice(2), InstrumentDevice.drift);
    expect(engine.simulatedDeviceValues(2), engineOrder(sound));
  });

  test('a device this build lacks, or values it cannot take, leave the '
      'instrument unavailable and its slot silent', () async {
    const unknown = AbletonSound(
      device: 'InstrumentUnknown',
      presetName: 'Glass',
      values: {'Volume': 0.5},
    );
    final short = AbletonSound(
      device: 'Drift',
      presetName: 'Short',
      values: {...driftSound().values}..remove('Lfo_Rate'),
    );
    for (final sound in [unknown, short]) {
      expect(repository.plays(sound), isFalse);
      expect(repository.apply(copyOf(sound)), EngineResult.ok);
      await pump();
      expect(repository.state.unavailable, {'a'});
      expect(engine.simulatedDevice(2), isNull);
      expect(repository.workingCopy.byId('a')!.sound, sound);
    }
    expect(repository.parametersOfDevice('InstrumentUnknown'), isEmpty);
  });

  test("a rack's effects are sent once, with its instrument, and leave with "
      'it', () async {
    AbletonSound rack(List<String> effects) => AbletonSound(
      device: 'Drift',
      presetName: 'Rack',
      values: driftSound().values,
      effects: [for (final device in effects) effectOf(device)],
    );
    List<InstrumentEffect> playing() => [
      for (final each in engine.simulatedEffects(2)) each.effect,
    ];
    int sent() {
      final calls = engine.instrumentCalls
          .where((call) => call == 'setInstrumentEffects')
          .length;
      engine.instrumentCalls.clear();
      return calls;
    }

    expect(repository.plays(rack(['Reverb'])), isTrue);
    repository.apply(copyOf(rack(['Saturator', 'Reverb'])));
    await pump();
    expect(playing(), [InstrumentEffect.saturator, InstrumentEffect.reverb]);
    expect(sent(), 1);
    // An edit of the instrument leaves them as they are.
    repository.apply(
      copyOf(rack(['Saturator', 'Reverb']).withValue('Lfo_Rate', 1)),
    );
    await pump();
    expect(sent(), 0);
    // A new epoch starts without them.
    engine
      ..stop()
      ..start(engine.defaultConfig);
    await pump();
    expect(playing(), [InstrumentEffect.saturator, InstrumentEffect.reverb]);
    repository.apply(copyOf(driftSound()));
    await pump();
    expect(playing(), isEmpty);
    // An effect this build lacks leaves the instrument silent.
    const echo = AbletonEffect(device: 'Echo', values: {});
    final unknown = AbletonSound(
      device: 'Drift',
      presetName: 'Rack',
      values: driftSound().values,
      effects: const [echo],
    );
    expect(repository.plays(unknown), isFalse);
    repository.apply(copyOf(unknown));
    await pump();
    expect(repository.state.unavailable, {'a'});
    expect(engine.simulatedDevice(2), isNull);
  });

  test("a Wavetable preset hands its oscillators' tables to the engine; "
      'one this console lacks plays the built-in table', () async {
    final asked = <String>[];
    final ticks = StreamController<EngineSnapshot>();
    final tables = InstrumentRepository(
      engine: engine,
      snapshots: ticks.stream,
      midiCaptures: OpenMidiCaptures(),
      wavetables: (name) async {
        asked.add(name);
        return name == 'Glass' ? Float32List(kWavetableFrame * 3) : null;
      },
    );
    addTearDown(() async {
      await tables.dispose();
      await ticks.close();
    });
    final sound = abletonDevices['InstrumentVector']!.soundOf(
      AbletonPresetReader.decode(
        devicePreset('InstrumentVector', {
          ...deviceStored('InstrumentVector'),
          'SpriteName1': 'Glass',
          'SpriteName2': 'Lost',
        }),
        name: 'Pad',
      ),
    )!;
    expect(sound.wavetables, ['Glass', 'Lost']);
    expect(tables.apply(copyOf(sound)), EngineResult.ok);
    ticks.add(engine.snapshot());
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(engine.simulatedDevice(2), InstrumentDevice.wavetable);
    expect(engine.simulatedWavetableFrames(2, 0), 3);
    expect(engine.simulatedWavetableFrames(2, 1), 0);
    // The same tables again are not read or sent again.
    asked.clear();
    tables.apply(copyOf(sound.withValues({...sound.values})));
    await Future<void>.delayed(Duration.zero);
    expect(asked, isEmpty);
  });

  test(
    'wavetables read once are kept, the oldest let go past 16; one that '
    'fails to read or is not whole frames plays the built-in table',
    () async {
      final asked = <String>[];
      final ticks = StreamController<EngineSnapshot>();
      final tables = InstrumentRepository(
        engine: engine,
        snapshots: ticks.stream,
        midiCaptures: OpenMidiCaptures(),
        wavetables: (name) async {
          asked.add(name);
          if (name == 'Broken') throw const FileSystemException('unreadable');
          if (name == 'Odd') return Float32List(kWavetableFrame + 1);
          return Float32List(kWavetableFrame);
        },
      );
      addTearDown(() async {
        await tables.dispose();
        await ticks.close();
      });
      Future<void> play(String one, String two) async {
        final sound = abletonDevices['InstrumentVector']!.soundOf(
          AbletonPresetReader.decode(
            devicePreset('InstrumentVector', {
              ...deviceStored('InstrumentVector'),
              'SpriteName1': one,
              'SpriteName2': two,
            }),
            name: 'Pad',
          ),
        )!;
        tables.apply(copyOf(sound));
        ticks.add(engine.snapshot());
        for (var i = 0; i < 4; i++) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      await play('Broken', 'Odd');
      expect(engine.simulatedWavetableFrames(2, 0), 0);
      expect(engine.simulatedWavetableFrames(2, 1), 0);
      for (var i = 0; i < 9; i++) {
        await play('T${2 * i}', 'T${2 * i + 1}');
      }
      expect(engine.simulatedWavetableFrames(2, 0), 1);
      asked.clear();
      // T17 is kept; T0 was let go when the 17th table was read.
      await play('T17', 'T0');
      expect(asked, ['T0']);
    },
  );

  test('with no wavetables given, a Wavetable preset plays the built-in '
      'tables', () async {
    final sound = abletonDevices['InstrumentVector']!.soundOf(
      AbletonPresetReader.decode(
        devicePreset('InstrumentVector', {
          ...deviceStored('InstrumentVector'),
          'SpriteName1': 'Glass',
        }),
        name: 'Pad',
      ),
    )!;
    expect(repository.apply(copyOf(sound)), EngineResult.ok);
    await pump();
    expect(engine.simulatedDevice(2), InstrumentDevice.wavetable);
    expect(engine.simulatedWavetableFrames(2, 0), 0);
  });

  group('a sample player', () {
    final simpler = abletonDevices['OriginalSimpler']!;
    final values = {
      for (final range in simpler.parameters) range.name: range.min,
    };

    SampleZone zone(String place, {double root = 60}) => SampleZone(
      place: place,
      values: {
        for (final range in simpler.zoneParameters) range.name: range.min,
        'RootKey': root,
        'SustainLoop/Mode': 2,
      },
    );

    AbletonSound sound(
      List<SampleZone> zones, {
      String device = 'OriginalSimpler',
    }) => AbletonSound(
      device: device,
      presetName: 'Keys',
      values: values,
      zones: zones,
    );

    Future<(InstrumentRepository, StreamController<EngineSnapshot>)> start(
      SampleReader samples,
    ) async {
      final ticks = StreamController<EngineSnapshot>();
      final player = InstrumentRepository(
        engine: engine,
        snapshots: ticks.stream,
        midiCaptures: OpenMidiCaptures(),
        samples: samples,
      );
      addTearDown(() async {
        await player.dispose();
        await ticks.close();
      });
      return (player, ticks);
    }

    Future<void> settle(StreamController<EngineSnapshot> ticks) async {
      ticks.add(engine.snapshot());
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<void> seconds(StreamController<EngineSnapshot> ticks, int n) async {
      for (var i = 0; i < 60 * n; i++) {
        await settle(ticks);
      }
    }

    final zoneNames = [for (final r in simpler.zoneParameters) r.name];

    test('hands the engine each zone this console holds, read once, with '
        "Simpler's loop played by its own settings", () async {
      final asked = <String>[];
      final (player, ticks) = await start((place) async {
        asked.add(place);
        if (place == 'Samples/Broken.wav') {
          throw const FileSystemException('unreadable');
        }
        if (place == 'Samples/Float.aif') {
          return LiveSample(
            channels: 2,
            sampleRate: 48000,
            float32: Float32List(8),
          );
        }
        return place == 'Samples/A.wav'
            ? LiveSample(
                channels: 1,
                sampleRate: 44100,
                int16: Int16List(6),
                markers: const [0, 3, 6],
              )
            : null;
      });
      final keys = sound([
        zone('Samples/A.wav'),
        zone('Samples/Lost.wav'),
        zone('Samples/Broken.wav'),
        zone('Samples/Float.aif', root: 72),
        const SampleZone(place: 'Samples/Bad.wav', values: {'RootKey': 1}),
      ]);
      expect(player.apply(copyOf(keys)), EngineResult.ok);
      await settle(ticks);
      expect(engine.simulatedDevice(2), InstrumentDevice.sampler);
      final sent = engine.simulatedSampleZones(2);
      expect(sent, hasLength(2));
      expect(sent.first.int16, hasLength(6));
      expect(sent.first.markers, [0, 3, 6]);
      expect(sent.first.sampleRate, 44100);
      expect(sent.last.float32, hasLength(8));
      expect(sent.last.channels, 2);
      expect(sent.last.settings[zoneNames.indexOf('RootKey')], 72);
      expect(sent.first.settings[zoneNames.indexOf('SustainLoop/Mode')], 0);
      expect(sent.first.settings[zoneNames.indexOf('ReleaseLoop/Mode')], 3);
      // The same zones again are not read or sent again.
      asked.clear();
      player.apply(copyOf(keys.withValues({...keys.values})));
      await settle(ticks);
      expect(asked, isEmpty);
      // A sample read once is not read again for other zones.
      player.apply(copyOf(sound([zone('Samples/A.wav', root: 61)])));
      await settle(ticks);
      expect(asked, isEmpty);
      expect(engine.simulatedSampleZones(2), hasLength(1));
      // A slot that plays another device lets its samples go.
      player.apply(copyOf(driftSound()));
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), isEmpty);
    });

    test('hands the engine how a warped zone follows the tempo', () async {
      final (player, ticks) = await start(
        (place) async => LiveSample(
          channels: 1,
          sampleRate: 48000,
          int16: Int16List(48000),
          onsets: const [0, 12000],
        ),
      );
      final plain = zone('Samples/A.wav');
      final warped = SampleZone(
        place: plain.place,
        values: {...plain.values, ...warpSettings(warpStored())!},
      );
      player.apply(copyOf(sound([plain, warped])));
      await settle(ticks);
      final sent = engine.simulatedSampleZones(2);
      expect(sent.first.warp, isNull);
      expect(sent.last.warp!.frames, [0, 24000]);
      expect(sent.last.warp!.onsets, [0, 12000]);
      expect(sent.last.settings, sent.first.settings);
    });

    test("Sampler plays each zone's own loop, over the whole sample", () async {
      final (player, ticks) = await start(
        (place) async =>
            LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(4)),
      );
      final sampler = abletonDevices['MultiSampler']!;
      final keys = sound([zone('Samples/A.wav')], device: 'MultiSampler');
      player.apply(copyOf(keys));
      await settle(ticks);
      final sent = engine.simulatedSampleZones(2).single;
      expect(sent.settings[zoneNames.indexOf('SustainLoop/Mode')], 2);
      final names = [for (final r in sampler.parameters) r.name];
      final played = sampler.engineValues(keys)!;
      expect(played[names.indexOf('Player/LoopModulators/SampleLength')], 1);
      expect(played[names.indexOf('Player/LoopModulators/LoopOn')], 0);
    });

    test('samples past 64 MiB let the oldest go; a set the engine refuses '
        'is sent again', () async {
      final asked = <String>[];
      final (player, ticks) = await start((place) async {
        asked.add(place);
        return LiveSample(
          channels: 1,
          sampleRate: 44100,
          float32: Float32List(9 << 20),
        );
      });
      player.apply(copyOf(sound([zone('Samples/A.wav')])));
      await settle(ticks);
      player.apply(copyOf(sound([zone('Samples/B.wav')])));
      await settle(ticks);
      asked.clear();
      // A was let go when B was read; B is kept.
      player.apply(
        copyOf(sound([zone('Samples/B.wav'), zone('Samples/A.wav')])),
      );
      await settle(ticks);
      expect(asked, ['Samples/A.wav']);
      // More zones than the engine takes are refused, and asked for again
      // at the next look.
      final many = sound([
        for (var i = 0; i <= kSamplerZonesMax; i++)
          zone('Samples/B.wav', root: i % 128),
      ]);
      player.apply(copyOf(many));
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), hasLength(2));
      asked.clear();
      player.apply(copyOf(many.withValues({...many.values})));
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), hasLength(2));
    });

    test('a sample copied in after its zone was sent is sent once asked '
        'again; a slot whose samples are still missing is not', () async {
      final held = <String>{'Samples/A.wav'};
      final gate = <String, Completer<void>>{};
      final (player, ticks) = await start((place) async {
        await gate[place]?.future;
        return held.contains(place)
            ? LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(2))
            : null;
      });
      player.apply(
        copyOf(sound([zone('Samples/A.wav'), zone('Samples/B.wav')])),
      );
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), hasLength(1));
      // B is still missing: nothing is sent, so no note is cut.
      engine.instrumentCalls.clear();
      await player.retryMissingSamples();
      await settle(ticks);
      expect(engine.instrumentCalls, isNot(contains('setInstrumentSamples')));
      // B arrives while other zones are asked for: those stand.
      held.add('Samples/B.wav');
      gate['Samples/B.wav'] = Completer<void>();
      final retry = player.retryMissingSamples();
      player.apply(copyOf(sound([zone('Samples/A.wav', root: 50)])));
      await settle(ticks);
      gate.remove('Samples/B.wav')!.complete();
      await retry;
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), hasLength(1));
      // Back to A and B, with B held now: both are sent at once.
      player.apply(
        copyOf(sound([zone('Samples/A.wav'), zone('Samples/C.wav')])),
      );
      await settle(ticks);
      held.add('Samples/C.wav');
      await player.retryMissingSamples();
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), hasLength(2));
      // A repository let go of sends nothing more.
      held.add('Samples/D.wav');
      player.apply(
        copyOf(sound([zone('Samples/A.wav'), zone('Samples/E.wav')])),
      );
      await settle(ticks);
      held.add('Samples/E.wav');
      await player.dispose();
      await player.retryMissingSamples();
    });

    group("Hybrid Reverb's response", () {
      final stereo = LiveSample(
        channels: 2,
        sampleRate: 44100,
        int16: Int16List.fromList([16384, 0, 0, -16384]),
      );
      final short = LiveSample(
        channels: 2,
        sampleRate: 44100,
        float32: Float32List.fromList([1, -1]),
      );
      AbletonSound reverb(List<String> samples, {double mix = 1}) =>
          AbletonSound(
            device: 'Drift',
            presetName: 'Rack',
            values: driftSound().values,
            effects: [
              AbletonEffect(
                device: 'Hybrid',
                values: {...effectOf('Hybrid').values, 'DryWet': mix},
                samples: samples,
              ),
            ],
          );
      InstrumentEffectSound? handed() =>
          engine.simulatedEffects(2).single.sound;

      test('is handed over with it, a file for each side', () async {
        final (player, ticks) = await start(
          (place) async => switch (place) {
            'Samples/L.wav' => stereo,
            'Samples/R.wav' => short,
            _ => LiveSample(
              channels: 1,
              sampleRate: 44100,
              int16: Int16List(2),
            ),
          },
        );
        player.apply(copyOf(reverb(['Samples/L.wav'])));
        await settle(ticks);
        expect(handed()!.samples, [0.5, 0, 0, -0.5]);
        expect(handed()!.channels, 2);
        expect(handed()!.sampleRate, 44100);
        player.apply(copyOf(reverb(['Samples/L.wav', 'Samples/R.wav'])));
        await settle(ticks);
        expect(handed()!.samples, [0.5, 0, 0, -0.5, 1, 0, -1, 0]);
        expect(handed()!.channels, 4);
        // Three channels are no response.
        player.apply(copyOf(reverb(['Samples/L.wav', 'Samples/Mono.wav'])));
        await settle(ticks);
        expect(handed(), isNull);
        player.apply(copyOf(reverb(const [])));
        await settle(ticks);
        expect(handed(), isNull);
      });

      test('is silent until its files are held, and then sent', () async {
        final held = {'Samples/L.wav'};
        final (player, ticks) = await start(
          (place) async => held.contains(place) ? stereo : null,
        );
        player.apply(copyOf(reverb(['Samples/L.wav', 'Samples/R.wav'])));
        await settle(ticks);
        expect(handed(), isNull);
        held.add('Samples/R.wav');
        await player.retryMissingSamples();
        await settle(ticks);
        expect(handed()!.channels, 4);
      });

      test('that does not fit leaves the slot without effects until it does, '
          'and costs nothing meanwhile', () async {
        // Longer than the player keeps: each file pushes out the other.
        final long = LiveSample(
          channels: 2,
          sampleRate: 44100,
          float32: Float32List(9 << 20),
        );
        var reads = 0;
        final (player, ticks) = await start((_) async {
          reads++;
          return long;
        });
        engine.room = 0;
        player.apply(copyOf(reverb(['Samples/L.wav', 'Samples/R.wav'])));
        await settle(ticks);
        expect(engine.simulatedEffects(2), isEmpty);
        engine.instrumentCalls.clear();
        reads = 0;
        await seconds(ticks, 2);
        expect(engine.instrumentCalls, isNot(contains('setInstrumentEffects')));
        expect(reads, 0);
        // They come whole: not without the response first.
        engine.room = 1 << 40;
        engine.instrumentCalls.clear();
        await seconds(ticks, 2);
        expect(handed()!.channels, equals(4));
        expect(
          engine.instrumentCalls.where((c) => c == 'setInstrumentEffects'),
          hasLength(1),
        );
      });

      test('that an engine that was not running did not take are sent with the '
          'next snapshot', () async {
        final (player, ticks) = await start((_) async => stereo);
        engine.refusal = le.EngineResult.notRunning;
        player.apply(copyOf(reverb(['Samples/L.wav', 'Samples/R.wav'])));
        await settle(ticks);
        expect(engine.simulatedEffects(2), isEmpty);
        engine.refusal = null;
        await settle(ticks);
        expect(handed()!.channels, equals(4));
      });

      test('that did not fit does not keep other effects from playing while '
          'their file is read', () async {
        final gate = Completer<void>();
        final (player, ticks) = await start((place) async {
          if (place == 'Samples/R.wav') await gate.future;
          return stereo;
        });
        engine.room = 0;
        player.apply(copyOf(reverb(['Samples/L.wav'])));
        await settle(ticks);
        expect(engine.simulatedEffects(2), isEmpty);
        player.apply(copyOf(reverb(['Samples/R.wav'])));
        await settle(ticks);
        expect(engine.simulatedEffects(2), hasLength(1));
        gate.complete();
        await settle(ticks);
      });

      test('read while a session opens, is sent once it is open '
          '(SEG-300)', () async {
        final gate = Completer<void>();
        final (player, ticks) = await start((place) async {
          await gate.future;
          return stereo;
        });
        player.apply(copyOf(reverb(['Samples/L.wav'])));
        await settle(ticks);
        player.holdSounds();
        gate.complete();
        await settle(ticks);
        await settle(ticks);
        expect(handed(), isNull);

        player.releaseSounds();
        await settle(ticks);
        expect(handed()!.channels, 2);
      });

      test('read too late, the effects asked for since stand', () async {
        final gate = Completer<void>();
        final (player, ticks) = await start((place) async {
          await gate.future;
          return stereo;
        });
        player.apply(copyOf(reverb(['Samples/L.wav'])));
        await settle(ticks);
        // Its effects play meanwhile, without the response.
        expect(engine.simulatedEffects(2).single.values.last, 1);
        expect(handed(), isNull);
        player.apply(copyOf(reverb(const [], mix: 0)));
        await settle(ticks);
        gate.complete();
        await settle(ticks);
        expect(engine.simulatedEffects(2).single.values.last, 0);
        expect(handed(), isNull);
      });
    });

    test('samples that do not fit leave the slot silent until they do, and '
        'cost nothing meanwhile (SEG-345)', () async {
      var reads = 0;
      final (player, ticks) = await start((place) async {
        reads++;
        return LiveSample(
          channels: 1,
          sampleRate: 44100,
          int16: Int16List(40 << 20),
        );
      });
      AbletonSound of(List<String> names) =>
          sound([for (final name in names) zone('Samples/$name.wav')]);
      player.apply(copyOf(of(['A'])));
      await settle(ticks);
      expect(engine.simulatedSampleZones(2), hasLength(1));

      // Two files, which three zones play: their size counts once each.
      engine.room = (160 << 20) - 1;
      player.apply(copyOf(of(['B', 'C', 'B'])));
      await settle(ticks);
      // The memory may be on its way back: A stays for a moment.
      expect(engine.simulatedSampleZones(2), hasLength(1));
      for (var i = 0; i < 12; i++) {
        await settle(ticks);
      }
      expect(engine.simulatedSampleZones(2), isEmpty);
      engine.instrumentCalls.clear();
      engine.asked = reads = 0;
      await seconds(ticks, 2);
      expect(engine.instrumentCalls, isNot(contains('setInstrumentSamples')));
      expect(reads, 0);
      // Once a second.
      expect(engine.asked, 2);

      engine.room = 160 << 20;
      await seconds(ticks, 1);
      expect(engine.simulatedSampleZones(2), hasLength(3));

      // One that was refused is not asked about once another is wanted.
      engine.room = 0;
      player.apply(copyOf(of(['B', 'C'])));
      await settle(ticks);
      engine.room = 1 << 40;
      player.apply(copyOf(of(['A'])));
      await settle(ticks);
      engine.asked = 0;
      await seconds(ticks, 1);
      expect(engine.asked, 0);
      expect(engine.simulatedSampleZones(2), hasLength(1));
    });

    test('a sound that fits once the one before it is gone plays at once '
        '(SEG-345)', () async {
      final (player, ticks) = await start(
        (_) async =>
            LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(4)),
      );
      engine
        ..room = 12
        ..sharesRoom = true;
      player.apply(copyOf(sound([zone('Samples/A.wav')])));
      await settle(ticks);
      player.apply(copyOf(sound([zone('Samples/B.wav')])));
      for (var i = 0; i < 9; i++) {
        await settle(ticks);
      }
      expect(engine.simulatedSampleZones(2), hasLength(1));
      expect(engine.asked, greaterThan(2));
    });

    test('sounds that wait are all sent once there is room '
        '(SEG-345)', () async {
      final (player, ticks) = await start(
        (_) async =>
            LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(4)),
      );
      engine.room = 0;
      InstrumentsWorkingCopy slots(List<int> slots) => InstrumentsWorkingCopy(
        instruments: [
          for (final slot in slots)
            Instrument(
              id: 'i$slot',
              name: 'I$slot',
              slot: slot,
              sound: sound([zone('Samples/$slot.wav')]),
            ),
        ],
      );
      player.apply(slots([0, 1, 2]));
      await settle(ticks);
      await seconds(ticks, 1);
      engine.room = 1 << 40;
      // One second, and a snapshot for each of the others.
      for (var i = 0; i < 64; i++) {
        await settle(ticks);
      }
      for (final slot in [0, 1, 2]) {
        expect(engine.simulatedSampleZones(slot), hasLength(1));
      }
    });

    test(
      'a sound that is refused although it fits waits too (SEG-345)',
      () async {
        final (player, ticks) = await start(
          (_) async =>
              LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(4)),
        );
        int handed() => engine.instrumentCalls
            .where((c) => c == 'setInstrumentSamples')
            .length;
        engine.refuseSamples = true;
        player.apply(copyOf(sound([zone('Samples/A.wav')])));
        await settle(ticks);
        await seconds(ticks, 1);
        engine.instrumentCalls.clear();
        await seconds(ticks, 14);
        // Each wait is twice as long as the one before.
        expect(handed(), lessThanOrEqualTo(9));
        engine.refuseSamples = false;
        await seconds(ticks, 16);
        expect(engine.simulatedSampleZones(2), hasLength(1));
      },
    );

    group('while a session opens (SEG-300)', () {
      InstrumentsWorkingCopy slots(Map<int, String> places) =>
          InstrumentsWorkingCopy(
            instruments: [
              for (final MapEntry(key: slot, value: place) in places.entries)
                Instrument(
                  id: 'i$slot',
                  name: 'I$slot',
                  slot: slot,
                  sound: sound([zone('Samples/$place.wav')]),
                ),
            ],
          );

      Future<LiveSample> read(String _) async =>
          LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(4));

      int handed() => engine.instrumentCalls
          .where((call) => call == 'setInstrumentSamples')
          .length;

      test('a slot lets a sound that goes go and is not given the next one '
          'until the loops are in, and one that stays plays on', () async {
        final (player, ticks) = await start(read);
        player.apply(slots({0: 'Stays', 1: 'Goes'}));
        await settle(ticks);
        engine.instrumentCalls.clear();

        player
          ..holdSounds()
          ..apply(slots({0: 'Stays', 1: 'Comes', 2: 'New'}));
        for (var i = 0; i < 9; i++) {
          await settle(ticks);
        }
        expect(engine.simulatedSampleZones(0), hasLength(1));
        expect(engine.simulatedSampleZones(1), isEmpty);
        expect(engine.simulatedSampleZones(2), isEmpty);
        expect(handed(), 1); // slot 1, emptied

        player.releaseSounds();
        await settle(ticks);
        expect(engine.simulatedSampleZones(1), hasLength(1));
        expect(engine.simulatedSampleZones(2), hasLength(1));
        expect(handed(), 3);
        expect(engine.simulatedDevice(1), InstrumentDevice.sampler);
      });

      test('a sound that stays goes as well when the loops need its memory, '
          'and comes back', () async {
        final (player, ticks) = await start(read);
        player.apply(slots({0: 'Stays'}));
        await settle(ticks);
        player.letSoundsGo(); // no session opens
        await settle(ticks);
        final held = engine.simulatedSampleZones(0);
        expect(held, hasLength(1));
        expect(player.soundBytes, held.single.int16!.lengthInBytes);

        player
          ..holdSounds()
          ..letSoundsGo();
        await settle(ticks);
        expect(engine.simulatedSampleZones(0), isEmpty);
        expect(player.soundBytes, 0);

        player.releaseSounds();
        await settle(ticks);
        expect(engine.simulatedSampleZones(0), hasLength(1));

        // The next Open keeps it again.
        player.holdSounds();
        await settle(ticks);
        expect(engine.simulatedSampleZones(0), hasLength(1));
      });

      test('a sound that is still being read is sent afterwards', () async {
        final gate = Completer<void>();
        final (player, ticks) = await start((place) async {
          await gate.future;
          return await read(place);
        });
        player.apply(slots({0: 'Slow'}));
        await settle(ticks);
        player.holdSounds();
        gate.complete();
        await settle(ticks);
        await settle(ticks);
        expect(engine.simulatedSampleZones(0), isEmpty);

        player.releaseSounds();
        await settle(ticks);
        expect(engine.simulatedSampleZones(0), hasLength(1));
      });

      group('samples that a slot still holds go', () {
        late Completer<void> gate;
        late bool held;
        late InstrumentRepository player;
        late StreamController<EngineSnapshot> ticks;

        setUp(() async {
          gate = Completer<void>();
          held = false;
          (player, ticks) = await start((place) async {
            if (place.contains('Next')) await gate.future;
            return place.contains('Missing') && !held
                ? null
                : await read(place);
          });
          player.apply(slots({0: 'Before'}));
          await settle(ticks);
        });

        Future<void> readNext() async {
          player.apply(slots({0: 'Next'}));
          await settle(ticks);
          player.holdSounds();
          gate.complete();
          await settle(ticks);
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), hasLength(1));
        }

        test('also after the next ones were read meanwhile', () async {
          await readNext();
          player.letSoundsGo();
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), isEmpty);
          expect(player.soundBytes, 0);

          player.releaseSounds();
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), hasLength(1));
        });

        test('also when the session has nothing for the slot', () async {
          await readNext();
          player
            ..apply(const InstrumentsWorkingCopy())
            ..releaseSounds();
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), isEmpty);
          expect(player.soundBytes, 0);
        });

        test('also after a missing one turned up meanwhile', () async {
          player.apply(
            InstrumentsWorkingCopy(
              instruments: [
                Instrument(
                  id: 'i0',
                  name: 'I0',
                  slot: 0,
                  sound: sound([
                    zone('Samples/Before.wav'),
                    zone('Samples/Missing.wav'),
                  ]),
                ),
              ],
            ),
          );
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), hasLength(1));
          player.holdSounds();
          held = true;
          await player.retryMissingSamples();
          player.letSoundsGo();
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), isEmpty);

          player.releaseSounds();
          await settle(ticks);
          expect(engine.simulatedSampleZones(0), hasLength(2));
        });
      });

      test('a sound that waits for room waits for the loops too', () async {
        final (player, ticks) = await start(read);
        engine.room = 0;
        player.apply(slots({0: 'Waits'}));
        await settle(ticks);
        player.holdSounds();
        engine.room = 1 << 40;
        await seconds(ticks, 2);
        expect(engine.simulatedSampleZones(0), isEmpty);

        player.releaseSounds();
        await seconds(ticks, 1);
        expect(engine.simulatedSampleZones(0), hasLength(1));
      });
    });

    test('zones that play one file share its samples, also in a sound that is '
        'larger than the samples kept read (SEG-333)', () async {
      final reads = <String>[];
      final (player, ticks) = await start((place) async {
        reads.add(place);
        return LiveSample(
          channels: 1,
          sampleRate: 44100,
          int16: Int16List(20 << 20),
        );
      });
      player.apply(
        copyOf(
          sound([
            for (var i = 0; i < 2; i++)
              for (final name in ['A', 'B']) zone('Samples/$name.wav'),
          ]),
        ),
      );
      await settle(ticks);
      expect(reads, ['Samples/A.wav', 'Samples/B.wav']);
      final zones = engine.simulatedSampleZones(2);
      expect(zones, hasLength(4));
      expect(zones[2].int16, same(zones[0].int16));
      expect(zones[3].int16, same(zones[1].int16));
      expect(zones[1].int16, isNot(same(zones[0].int16)));
    });

    test('with no samples given, a sample player plays silence', () async {
      expect(
        repository.apply(copyOf(sound([zone('Samples/A.wav')]))),
        EngineResult.ok,
      );
      await pump();
      await Future<void>.delayed(Duration.zero);
      expect(engine.simulatedDevice(2), InstrumentDevice.sampler);
      expect(engine.simulatedSampleZones(2), isEmpty);
    });

    test('zones still being read when other ones are asked for are dropped, '
        'and an engine that starts over is handed them again', () async {
      final gate = Completer<void>();
      final (player, ticks) = await start((place) async {
        if (place == 'Samples/Slow.wav') await gate.future;
        return LiveSample(channels: 1, sampleRate: 44100, int16: Int16List(2));
      });
      player.apply(copyOf(sound([zone('Samples/Slow.wav')])));
      await settle(ticks);
      player.apply(copyOf(sound([zone('Samples/A.wav')])));
      await settle(ticks);
      gate.complete();
      await settle(ticks);
      expect(engine.simulatedSampleZones(2).single.int16, hasLength(2));
      engine.instrumentCalls.clear();
      engine.resetSimulatedInstruments();
      await settle(ticks);
      expect(engine.instrumentCalls, contains('setInstrumentSamples'));
    });
  });

  group('a device with pads', () {
    final impulse = abletonDevices['InstrumentImpulse']!;
    final values = {
      for (final range in impulse.parameters) range.name: range.min,
    };

    SampleZone pad(String place, int slot) => SampleZone(
      place: place,
      values: {'Slot': slot.toDouble(), 'Start': 5, 'End': 900.5},
    );

    AbletonSound kit(List<SampleZone> zones) => AbletonSound(
      device: 'InstrumentImpulse',
      presetName: 'Kit',
      values: values,
      zones: zones,
    );

    test("hands the engine each slot's sample this console holds, apart "
        "from the sample player's zones", () async {
      final held = {'Samples/Kick.wav'};
      final ticks = StreamController<EngineSnapshot>();
      final player = InstrumentRepository(
        engine: engine,
        snapshots: ticks.stream,
        midiCaptures: OpenMidiCaptures(),
        samples: (place) async => held.contains(place)
            ? LiveSample(
                channels: 2,
                sampleRate: 44100,
                int16: Int16List(8),
                markers: const [0, 2, 4],
              )
            : null,
      );
      addTearDown(() async {
        await player.dispose();
        await ticks.close();
      });
      Future<void> settle() async {
        ticks.add(engine.snapshot());
        for (var i = 0; i < 6; i++) {
          await Future<void>.delayed(Duration.zero);
        }
      }

      final sound = kit([
        pad('Samples/Kick.wav', 3),
        pad('Samples/Lost.wav', 4),
      ]);
      expect(player.plays(sound), isTrue);
      expect(player.apply(copyOf(sound)), EngineResult.ok);
      await settle();
      expect(engine.simulatedDevice(2), InstrumentDevice.impulse);
      expect(engine.simulatedDeviceValues(2), impulse.engineValues(sound));
      final sent = engine.simulatedPadSamples(2).single;
      expect(sent.pad, 3);
      expect(sent.start, 5);
      expect(sent.end, 900.5);
      expect(sent.channels, 2);
      expect(sent.sampleRate, 44100);
      expect(sent.int16, hasLength(8));
      expect(sent.markers, [0, 2, 4]);
      expect(engine.simulatedSampleZones(2), isEmpty);
      // The same samples again are not sent again.
      engine.instrumentCalls.clear();
      player.apply(copyOf(sound.withValues({...sound.values})));
      await settle();
      expect(engine.instrumentCalls, isNot(contains('setPadSamples')));
      // An engine that starts over is handed them again.
      engine.resetSimulatedInstruments();
      await settle();
      expect(engine.instrumentCalls, contains('setPadSamples'));
      expect(engine.simulatedPadSamples(2), hasLength(1));
      // A slot sent without a sample it names is sent again once it can
      // be read.
      held.add('Samples/Lost.wav');
      await player.retryMissingSamples();
      await settle();
      expect(engine.simulatedPadSamples(2), hasLength(2));
      // Pads that do not fit are silent until they do (SEG-345).
      engine.room = 0;
      player.apply(copyOf(kit([pad('Samples/Kick.wav', 5)])));
      for (var i = 0; i < 14; i++) {
        await settle();
      }
      expect(engine.simulatedPadSamples(2), isEmpty);
      engine.instrumentCalls.clear();
      for (var i = 0; i < 60; i++) {
        await settle();
      }
      expect(engine.instrumentCalls, isNot(contains('setPadSamples')));
      engine.room = 1 << 40;
      for (var i = 0; i < 60; i++) {
        await settle();
      }
      expect(engine.simulatedPadSamples(2).single.pad, 5);
      // A slot that plays another device with pads hands them to it.
      final cell = abletonDevices['DrumCell']!;
      player.apply(
        copyOf(
          AbletonSound(
            device: 'DrumCell',
            presetName: 'Kick',
            values: {
              for (final range in cell.parameters) range.name: range.min,
            },
            zones: const [
              SampleZone(place: 'Samples/Kick.wav', values: {'Slot': 0}),
            ],
          ),
        ),
      );
      await settle();
      const drumSampler = InstrumentDevice.drumSampler;
      expect(engine.simulatedDevice(2), drumSampler);
      expect(engine.simulatedPadSamples(2), isEmpty);
      final kick = engine.simulatedPadSamples(2, device: drumSampler).single;
      expect(kick.pad, 0);
      expect(kick.int16, hasLength(8));
      // A slot that plays another device lets its samples go.
      player.apply(copyOf(driftSound()));
      await settle();
      expect(engine.simulatedPadSamples(2, device: drumSampler), isEmpty);
    });
  });

  group('a rack', () {
    final held = <String>{};
    final broken = <String>{};
    LiveSample? sampleAt(String place) => held.contains(place)
        ? LiveSample(
            channels: 2,
            // One with no rate is none the engine takes.
            sampleRate: broken.contains(place) ? 0 : 44100,
            int16: Int16List(8),
          )
        : null;
    late InstrumentRepository player;
    late StreamController<EngineSnapshot> ticks;

    final reads = <String>[];

    /// What a read waits for, if anything.
    Completer<void>? gate;

    setUp(() {
      gate = null;
      held
        ..clear()
        ..addAll(['Samples/Kick.wav', 'Samples/Hall.wav']);
      broken.clear();
      reads.clear();
      ticks = StreamController<EngineSnapshot>();
      player = InstrumentRepository(
        engine: engine,
        snapshots: ticks.stream,
        midiCaptures: OpenMidiCaptures(),
        samples: (place) async {
          reads.add(place);
          await gate?.future;
          return sampleAt(place);
        },
        wavetables: (name) async => Float32List(kWavetableFrame),
      );
    });

    tearDown(() async {
      await player.dispose();
      await ticks.close();
    });

    Future<void> settle() async {
      ticks.add(engine.snapshot());
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<void> seconds(int n) async {
      for (var i = 0; i < 60 * n; i++) {
        await settle();
      }
    }

    AbletonSound device(
      String name, {
      List<SampleZone> zones = const [],
      List<String> wavetables = const [],
    }) => AbletonSound(
      device: name,
      presetName: '',
      values: {
        for (final range in abletonDevices[name]!.parameters)
          range.name: range.min,
      },
      zones: zones,
      wavetables: wavetables,
    );
    SampleZone zone(String device, String place) => SampleZone(
      place: place,
      values: {
        for (final range in abletonDevices[device]!.zoneParameters)
          range.name: range.max,
      },
    );
    AbletonSound kit() => AbletonSound(
      device: 'DrumGroupDevice',
      presetName: 'Kit',
      values: const {},
      chains: [
        AbletonChain(
          sound: device(
            'MultiSampler',
            zones: [zone('MultiSampler', 'Samples/Kick.wav')],
          ),
          pad: const ChainPad(note: 36, plays: 60),
          output: 0,
        ),
        AbletonChain(
          sound: device(
            'InstrumentImpulse',
            zones: [
              zone('InstrumentImpulse', 'Samples/Kick.wav'),
              zone('InstrumentImpulse', 'Samples/Lost.wav'),
            ],
          ),
        ),
        AbletonChain(
          sound: device('InstrumentVector', wavetables: const ['', 'Saw']),
        ),
        AbletonChain(
          sound: device(
            'DrumCell',
            zones: [zone('DrumCell', 'Samples/Kick.wav')],
          ),
        ),
      ],
      returns: [
        AbletonReturn(
          effects: [
            AbletonEffect(
              device: 'Hybrid',
              values: effectOf('Hybrid').values,
              samples: const ['Samples/Hall.wav'],
            ),
          ],
        ),
      ],
      effects: [effectOf('Reverb')],
    );

    test('read while a session opens, is sent once it is open '
        '(SEG-300)', () async {
      final reading = gate = Completer<void>();
      player.apply(copyOf(kit()));
      await settle();
      player.holdSounds();
      reading.complete();
      await settle();
      await settle();
      expect(engine.simulatedRack(2), isEmpty);

      player.releaseSounds();
      await settle();
      expect(engine.simulatedRack(2), hasLength(5));
    });

    test('is handed over with all it plays, once', () async {
      final sound = kit();
      expect(player.plays(sound), isTrue);
      expect(player.apply(copyOf(sound)), EngineResult.ok);
      await settle();
      expect(engine.simulatedDevice(2), InstrumentDevice.rack);
      expect(engine.simulatedEffects(2), hasLength(1));
      final [kick, pads, table, cell, hall] = engine.simulatedRack(2);
      expect(kick.zones.single.int16, hasLength(8));
      expect(kick.samples, isEmpty);
      expect(kick.out, 0);
      expect(pads.zones, isEmpty);
      expect(pads.samples, hasLength(1));
      expect(
        [for (final table in table.wavetables) table.length],
        [0, kWavetableFrame],
      );
      expect(cell.zones, isEmpty);
      expect(cell.samples.single.pad, 0);
      expect(hall.effects.single.sound!.frames, 4);
      engine.instrumentCalls.clear();
      await settle();
      player.apply(copyOf(sound));
      await settle();
      expect(engine.instrumentCalls, isNot(contains('setInstrumentRack')));

      // A sample copied in later.
      await player.retryMissingSamples();
      expect(engine.instrumentCalls, isNot(contains('setInstrumentRack')));
      held.add('Samples/Lost.wav');
      await player.retryMissingSamples();
      await settle();
      expect(engine.simulatedRack(2)[1].samples, hasLength(2));

      // An engine that starts over is handed it again.
      engine.resetSimulatedInstruments();
      await settle();
      expect(engine.instrumentCalls, contains('setInstrumentRack'));

      // A slot that plays another device lets it go.
      player.apply(copyOf(driftSound()));
      await settle();
      expect(engine.simulatedRack(2), isEmpty);
    });

    test('plays without a sample the engine does not take', () async {
      held.add('Samples/Lost.wav');
      broken.add('Samples/Kick.wav');
      player.apply(copyOf(kit()));
      await settle();
      final [kick, pads, _, _, _] = engine.simulatedRack(2);
      expect(kick.zones, isEmpty);
      expect(pads.samples, hasLength(1));
    });

    test('the engine has no memory for stops the one before', () async {
      player.apply(copyOf(kit()));
      await settle();
      expect(engine.simulatedRack(2), isNotEmpty);
      engine.refusal = le.EngineResult.capacity;
      final second = AbletonSound(
        device: 'InstrumentGroupDevice',
        presetName: 'Two',
        values: const {},
        chains: [AbletonChain(sound: driftSound())],
      );
      player.apply(copyOf(second));
      await settle();
      expect(engine.simulatedRack(2), isEmpty);
      // One that an engine that was not running did not take is sent again.
      engine.refusal = le.EngineResult.notRunning;
      player.apply(copyOf(kit()));
      await settle();
      expect(engine.simulatedRack(2), isEmpty);
      engine.refusal = null;
      await settle();
      expect(engine.simulatedRack(2), hasLength(5));
    });

    test('that does not fit is silent until it does, and costs nothing '
        'meanwhile (SEG-376)', () async {
      player.apply(copyOf(kit()));
      await settle();
      final whole = engine.instrumentRackBytes(engine.simulatedRack(2));
      expect(whole, greaterThan(0));
      // The same kit, as another sound.
      engine
        ..room = whole - 1
        ..instrumentCalls.clear();
      player.apply(copyOf(kit()));
      for (var i = 0; i < 12; i++) {
        await settle();
      }
      // The one before has stopped.
      expect(engine.simulatedRack(2), isEmpty);
      await seconds(1);
      engine.instrumentCalls.clear();
      engine.asked = 0;
      reads.clear();
      await seconds(2);
      expect(engine.asked, 2);
      expect(reads, isEmpty);
      expect(engine.instrumentCalls, isNot(contains('setInstrumentRack')));

      engine.room = whole;
      await seconds(1);
      expect(engine.simulatedRack(2), hasLength(5));

      // One that was refused is not asked about once another is wanted.
      engine.room = 0;
      player.apply(copyOf(kit()));
      await settle();
      player.apply(copyOf(driftSound()));
      await settle();
      engine.asked = 0;
      await seconds(1);
      expect(engine.asked, 0);
      expect(engine.simulatedRack(2), isEmpty);
    });

    test('that is refused although it fits waits too (SEG-376)', () async {
      int handed() =>
          engine.instrumentCalls.where((c) => c == 'setInstrumentRack').length;
      engine.refusal = le.EngineResult.capacity;
      player.apply(copyOf(kit()));
      await settle();
      await seconds(1);
      engine.instrumentCalls.clear();
      await seconds(14);
      // Each wait is twice as long as the one before.
      expect(handed(), inInclusiveRange(1, 9));
      expect(engine.simulatedRack(2), isEmpty);
      engine.refusal = null;
      await seconds(16);
      expect(engine.simulatedRack(2), hasLength(5));
    });

    test('asked for while another is read, the last stands', () async {
      await settle();
      final first = kit();
      final second = AbletonSound(
        device: 'InstrumentGroupDevice',
        presetName: 'Two',
        values: const {},
        chains: [AbletonChain(sound: driftSound())],
      );
      player
        ..apply(copyOf(first))
        ..apply(copyOf(second));
      await settle();
      expect(engine.simulatedRack(2), hasLength(1));
    });

    test('with a part this build does not play is silent', () async {
      const wrong = AbletonSound(
        device: 'DrumGroupDevice',
        presetName: 'Kit',
        values: {'On': 1},
      );
      expect(player.plays(wrong), isFalse);
      player.apply(copyOf(wrong));
      await settle();
      expect(engine.simulatedDevice(2), isNull);
      expect(player.state.unavailable, {'a'});
    });
  });

  test('drafts are refused where they do not belong', () async {
    repository.apply(copyOf(driftSound()));
    await pump();
    expect(repository.setParamDraft('a', 0, 50), EngineResult.invalid);
    expect(
      repository.setDeviceParamDraft('a', 'Unknown', 1),
      EngineResult.invalid,
    );
    expect(
      repository.setDeviceParamDraft('a', 'Lfo_Rate', double.nan),
      EngineResult.invalid,
    );
    expect(
      repository.setDeviceParamDraft('b', 'Lfo_Rate', 1),
      EngineResult.invalid,
    );
    repository.apply(copyOf(const PatchSound(id: 'pad', params: [42, 60, 72])));
    expect(
      repository.setDeviceParamDraft('a', 'Lfo_Rate', 1),
      EngineResult.invalid,
    );
  });

  test('a new synth epoch loads the device again, without its draft', () async {
    final sound = driftSound();
    repository.apply(copyOf(sound));
    await pump();
    repository.setDeviceParamDraft('a', 'Lfo_Rate', 9);
    engine
      ..stop()
      ..start(engine.defaultConfig);
    deviceCalls();
    await pump();
    expect(deviceCalls(), contains('setInstrumentDevice'));
    expect(engine.simulatedDeviceValues(2), engineOrder(sound));
    expect(repository.state.deviceDrafts, isEmpty);
  });
}
