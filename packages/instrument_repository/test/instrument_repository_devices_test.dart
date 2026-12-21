import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;

import 'helpers/presets.dart';

/// Instruments that play a Live device's sound (SEG-109).
void main() {
  late MockAudioEngine engine;
  late StreamController<EngineSnapshot> snapshots;
  late InstrumentRepository repository;

  setUp(() {
    engine = MockAudioEngine()..start(MockAudioEngine().defaultConfig);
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
      device: 'InstrumentImpulse',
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
      device: 'InstrumentImpulse',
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
    expect(repository.parametersOfDevice('InstrumentImpulse'), isEmpty);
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
