@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:wav_codec/wav_codec.dart';

import 'helpers/fake_storage_io.dart';

/// Whole recordings through the repository and the real engine: armed,
/// played, finalized and rendered, each stem against what the engine played.
void main() {
  const loop = 4800;
  const block = 64;

  late Directory tempDir;
  late PumpedNativeEngine engine;
  late PerformanceRepository repository;
  late List<double> live;

  /// Runs [frames] frames with [input] on the jack, keeping the output.
  void play(int frames, {double input = 0}) {
    final output = Float32List(block);
    for (var at = 0; at < frames; at += block) {
      final n = frames - at < block ? frames - at : block;
      engine.pump(frames: n, input: input, output: output);
      live.addAll(output.take(n));
      engine.snapshot();
    }
  }

  void overdub() {
    expect(engine.record(), le.EngineResult.ok);
    play(loop ~/ 2, input: .2);
    expect(engine.record(), le.EngineResult.ok);
    play(3 * loop);
  }

  /// A take, playing.
  void take() {
    expect(engine.record(), le.EngineResult.ok);
    play(loop, input: .3);
    expect(engine.record(), le.EngineResult.ok);
    play(2 * loop);
  }

  Future<String> arm() async {
    // The arm waits for the callback to apply it.
    EngineResult? armed;
    unawaited(repository.arm().then((result) => armed = result));
    while (armed == null) {
      engine.pump(frames: 0);
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(armed, EngineResult.ok);
    live.clear();
    play(1000);
    return repository.armedDirectory!;
  }

  Future<bool> rendered() async {
    while (!repository.renderProgress.done) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return repository.renderTrackStatuses
        .singleWhere((status) => status.channel == 0)
        .succeeded;
  }

  Float32List stem(String dir) => WavCodec.decodeFloat32(
    File('$dir/stems/dry/track0-lane0.wav').readAsBytesSync(),
  ).samples;

  void expectStemIsLive(String dir) {
    final samples = stem(dir);
    expect(samples.length, live.length);
    for (var i = 0; i < samples.length; i++) {
      if ((samples[i] - live[i]).abs() < 1e-4) continue;
      fail('frame $i: the stem has ${samples[i]}, live was ${live[i]}');
    }
  }

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('segno_history_replay');
    live = [];
    engine = PumpedNativeEngine();
    expect(
      engine.start(
        const le.EngineConfig(
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      ),
      le.EngineResult.ok,
    );
    expect(
      engine.setMonitorInputMute(input: 0, muted: true),
      le.EngineResult.ok,
    );
    engine.pump(frames: 0);
    repository = PerformanceRepository(
      bootId: () => '',
      storageIo: fakeStorageIo,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => tempDir.path,
    );
  });

  tearDown(() {
    repository.dispose();
    engine.dispose();
    tempDir.deleteSync(recursive: true);
  });

  test('an overdub plays in the stem from where it was heard', () async {
    take();
    final dir = await arm();
    overdub();
    expect(await repository.disarmAndFinalize(), EngineResult.ok);
    expect(await rendered(), isTrue);
    expectStemIsLive(dir);
  });

  test('an overdub that fades out as the recording starts', () async {
    take();
    expect(engine.record(), le.EngineResult.ok);
    play(loop ~/ 2, input: .2);
    expect(engine.record(), le.EngineResult.ok);
    play(block);
    expect(engine.snapshot().tracks.first.layerInFlight, isTrue);
    final dir = await arm();
    play(3 * loop);
    expect(await repository.disarmAndFinalize(), EngineResult.ok);
    expect(await rendered(), isTrue);
    expectStemIsLive(dir);
  });

  test('an overdub, Undo and Clear play in the stem as live did', () async {
    take();
    final dir = await arm();
    overdub();
    expect(engine.undo(), le.EngineResult.ok);
    play(loop);
    expect(engine.clearUndoable(), le.EngineResult.ok);
    play(1000);
    expect(await repository.disarmAndFinalize(), EngineResult.ok);

    final manifest = jsonDecode(
      File('$dir/performance.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final layers = (manifest['layers'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    expect(layers.map((layer) => layer['kind']), [0, 2, 1]);
    expect(manifest['finalized'], isTrue);
    expect(await rendered(), isTrue);
    expectStemIsLive(dir);

    // An image that is gone fails the stem.
    File('$dir/${layers[1]['filename']}').deleteSync();
    expect(engine.renderBegin(dir), le.EngineResult.ok);
    expect(await rendered(), isFalse);
  });

  test('a take cleared and recorded again keeps both in the stem', () async {
    take();
    final dir = await arm();
    expect(engine.clear(), le.EngineResult.ok);
    play(1000);
    expect(engine.record(), le.EngineResult.ok);
    play(loop, input: .1);
    expect(engine.record(), le.EngineResult.ok);
    play(2 * loop);
    expect(await repository.disarmAndFinalize(), EngineResult.ok);
    expect(await rendered(), isTrue);
    final samples = stem(dir);
    expect(samples[500], closeTo(live[500], 1e-4));
    expect(samples.last, closeTo(live.last, 1e-4));
  });
}
