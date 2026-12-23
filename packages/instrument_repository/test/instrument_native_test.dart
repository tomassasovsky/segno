@Tags(['fuzz'])
library;

import 'dart:async';

import 'package:ableton_preset/ableton_preset.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:instrument_repository/src/ableton_devices.dart';
import 'package:segno_engine/segno_engine.dart' hide EngineResult;
import 'package:segno_engine/segno_engine.dart' as le;

import 'helpers/presets.dart';

/// The repository against the REAL engine through the device-free pump.
void main() {
  test(
    'plays a note through the repository and sees it on the snapshot',
    () async {
      final engine = PumpedNativeEngine();
      final snapshots = StreamController<EngineSnapshot>();
      final repository = InstrumentRepository(
        engine: engine,
        snapshots: snapshots.stream,
        midiCaptures: OpenMidiCaptures(),
      );
      addTearDown(() async {
        await repository.dispose();
        await snapshots.close();
        engine.dispose();
      });
      expect(
        engine.start(
          const EngineConfig(
            inputChannels: 1,
            outputChannels: 2,
            maxLoopFrames: 48000,
          ),
        ),
        le.EngineResult.ok,
      );
      Future<void> tick() async {
        snapshots.add(engine.snapshot());
        await Future<void>.delayed(Duration.zero);
      }

      final copy = const InstrumentsWorkingCopy()
          .add(
            id: 'keys',
            name: 'Keys',
            sound: const PatchSound(id: 'pad', params: [42, 60, 0]),
          )
          .copy!;
      expect(repository.apply(copy), EngineResult.ok);
      await tick(); // the first epoch sends the slot
      engine.pump(frames: 0);
      expect(engine.snapshot().instruments.patches[0], isNot(-1));

      final token = repository.notes.press('keys', const [60, 64, 67])!;
      engine.pump(frames: 256);
      await tick();
      expect(engine.snapshot().instruments.voices[0], 3);
      expect(repository.state.voices, {'keys': 3});

      repository.notes.release(token);
      for (var i = 0; i < 48; i++) {
        engine.pump();
      }
      await tick();
      expect(repository.state.voices, {'keys': 0});
    },
  );

  test('plays a Drift preset through the repository', () async {
    final engine = PumpedNativeEngine();
    final snapshots = StreamController<EngineSnapshot>();
    final repository = InstrumentRepository(
      engine: engine,
      snapshots: snapshots.stream,
      midiCaptures: OpenMidiCaptures(),
    );
    addTearDown(() async {
      await repository.dispose();
      await snapshots.close();
      engine.dispose();
    });
    expect(
      engine.start(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 2,
          maxLoopFrames: 48000,
        ),
      ),
      le.EngineResult.ok,
    );
    final copy = const InstrumentsWorkingCopy()
        .add(id: 'drift', name: 'Drift', sound: driftSound())
        .copy!;
    expect(repository.apply(copy), EngineResult.ok);
    snapshots.add(engine.snapshot());
    await Future<void>.delayed(Duration.zero);
    expect(repository.state.unavailable, isEmpty);
    repository.notes.press('drift', const [48]);
    engine.pump(frames: 256);
    expect(engine.snapshot().instruments.voices[0], greaterThan(0));
    expect(engine.snapshot().instruments.patches[0], -1);
    expect(
      repository.setDeviceParamDraft('drift', 'Filter_Frequency', 880),
      EngineResult.ok,
    );
  });

  for (final device in const [
    'Operator',
    'InstrumentMeld',
    'UltraAnalog',
    'LoungeLizard',
    'StringStudio',
    'Collision',
    'InstrumentVector',
  ]) {
    test('plays a $device preset through the repository', () async {
      final engine = PumpedNativeEngine();
      final snapshots = StreamController<EngineSnapshot>();
      final repository = InstrumentRepository(
        engine: engine,
        snapshots: snapshots.stream,
        midiCaptures: OpenMidiCaptures(),
      );
      addTearDown(() async {
        await repository.dispose();
        await snapshots.close();
        engine.dispose();
      });
      expect(
        engine.start(
          const EngineConfig(
            inputChannels: 1,
            outputChannels: 2,
            maxLoopFrames: 48000,
          ),
        ),
        le.EngineResult.ok,
      );
      final sound = abletonDevices[device]!.soundOf(
        AbletonPresetReader.decode(
          devicePreset(device, deviceStored(device)),
          name: 'One',
        ),
      )!;
      final copy = const InstrumentsWorkingCopy()
          .add(id: 'one', name: 'One', sound: sound)
          .copy!;
      expect(repository.apply(copy), EngineResult.ok);
      snapshots.add(engine.snapshot());
      await Future<void>.delayed(Duration.zero);
      expect(repository.state.unavailable, isEmpty);
      repository.notes.press('one', const [48]);
      engine.pump(frames: 256);
      expect(engine.snapshot().instruments.voices[0], greaterThan(0));
      expect(engine.snapshot().instruments.patches[0], -1);
    });
  }
}
