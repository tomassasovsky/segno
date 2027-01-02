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

/// Takes cut off while the real engine records them, as a power cut does, and
/// recovered from a copy of their folder (SEG-327). Every track must have its
/// sound in the recovered take.
void main() {
  const loop = 4800;
  const block = 64;

  late Directory tempDir;
  late _QuickCheckpoints engine;
  late PerformanceRepository repository;
  late List<double> live;
  var cuts = 0;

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

  void record() {
    expect(engine.record(), le.EngineResult.ok);
    play(loop, input: .3);
    expect(engine.record(), le.EngineResult.ok);
    play(2 * loop);
  }

  void overdub() {
    expect(engine.record(), le.EngineResult.ok);
    play(loop ~/ 2, input: .2);
    expect(engine.record(), le.EngineResult.ok);
    play(3 * loop);
  }

  Future<String> arm() async {
    EngineResult? armed;
    unawaited(repository.arm().then((r) => armed = r));
    while (armed == null) {
      engine.pump(frames: 0);
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(armed, EngineResult.ok);
    live.clear();
    play(1000);
    return repository.armedDirectory!;
  }

  /// Long enough for several drain cycles and checkpoints: what a take is
  /// going to put on its drive by itself is there.
  Future<void> written() =>
      Future<void>.delayed(const Duration(milliseconds: 1200));

  void copy(Directory from, Directory to) {
    to.createSync(recursive: true);
    for (final entity in from.listSync()) {
      final name = entity.path.split('/').last;
      if (entity is Directory) {
        copy(entity, Directory('${to.path}/$name'));
      } else if (entity is File) {
        try {
          entity.copySync('${to.path}/$name');
        } on FileSystemException {
          // A temporary file the drain renamed meanwhile.
        }
      }
    }
  }

  /// The drive as it is now, in a folder of its own.
  Directory cut() {
    final to = Directory('${tempDir.path}/cut${cuts++}');
    copy(Directory('${tempDir.path}/exports'), to);
    return to;
  }

  /// Recovers the take [dir] from the copy [exports], as the start after a
  /// power cut does.
  Future<String> recover(Directory exports, String dir) async {
    final copied = '${exports.path}/${dir.split('/').last}';
    final other = PumpedNativeEngine();
    expect(
      other.start(const le.EngineConfig(maxLoopFrames: 48000)),
      le.EngineResult.ok,
    );
    final recovering = PerformanceRepository(
      bootId: () => 'the next boot',
      storageIo: le.NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: other,
      exportsRoot: () async => exports.path,
    );
    addTearDown(() {
      recovering.dispose();
      other.dispose();
    });
    await recovering.recoverCapture(copied);
    while (!recovering.renderProgress.done) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return copied;
  }

  /// The track of the recovered take in [dir] has its sound: nothing is
  /// missing from the list, the take is at least [atLeast] frames long, and
  /// the track is what was heard.
  void expectEverySound(String dir, {required int atLeast}) {
    final index = jsonDecode(
      File('$dir/stems/stems.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(index['partial'], isNull, reason: 'stems.json: $index');
    final stem = WavCodec.decodeFloat32(
      File('$dir/stems/dry/track0-lane0.wav').readAsBytesSync(),
    ).samples;
    expect(stem.length, greaterThanOrEqualTo(atLeast));
    for (var i = 0; i < stem.length; i++) {
      if ((stem[i] - live[i]).abs() < 1e-4) continue;
      fail('frame $i: the stem has ${stem[i]}, live was ${live[i]}');
    }
  }

  group('a take recovered after a power cut', () {
    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('segno_recovered_take');
      live = [];
      cuts = 0;
      engine = _QuickCheckpoints();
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
      final exports = Directory('${tempDir.path}/exports')..createSync();
      repository = PerformanceRepository(
        bootId: () => '',
        storageIo: le.NativeStorageIo.new,
        guards: GuardRegistry(),
        engine: engine,
        exportsRoot: () async => exports.path,
      );
    });

    tearDown(() {
      engine.perfDisarm();
      repository.dispose();
      engine.dispose();
      tempDir.deleteSync(recursive: true);
    });

    test('has the sound of its track when performance.json is older than the '
        'checkpoint', () async {
      record();
      final dir = await arm();
      await written();
      // Nothing syncs this file while the take runs, so a power cut can leave
      // an earlier one.
      final older = File('$dir/performance.json').readAsStringSync();
      overdub();
      expect(engine.undo(), le.EngineResult.ok);
      play(2 * loop);
      await written();
      final exports = cut();
      File('${exports.path}/${dir.split('/').last}/performance.json')
          .writeAsStringSync(older);
      expectEverySound(await recover(exports, dir), atLeast: live.length);
    });

    test('has the sound of its track when performance.json is lost', () async {
      record();
      final dir = await arm();
      overdub();
      expect(engine.undo(), le.EngineResult.ok);
      play(2 * loop);
      await written();
      final exports = cut();
      File('${exports.path}/${dir.split('/').last}/performance.json')
          .deleteSync();
      expectEverySound(await recover(exports, dir), atLeast: live.length);
    });

    test('has the sound of a loop recorded in it when the power goes after '
        'Stop, while the take is saved', () async {
      final dir = await arm();
      record();
      engine.saving = true;
      final stop = repository.disarmAndFinalize();
      await written();
      final exports = cut();
      engine.saving = false;
      expect(await stop, EngineResult.ok);
      expectEverySound(await recover(exports, dir), atLeast: live.length);
    });
  });
}

/// The real engine, with a checkpoint every 100 ms instead of 5 s.
class _QuickCheckpoints extends PumpedNativeEngine {
  /// Keeps a stopped take as one that is still being saved.
  bool saving = false;

  @override
  le.EngineSnapshot snapshot() {
    final snapshot = super.snapshot();
    return saving ? snapshot.copyWith(isPerfSaving: true) : snapshot;
  }

  @override
  le.EngineResult perfArm(le.PerfTarget target) => super.perfArm(
    le.PerfTarget(
      captureDir: target.captureDir,
      takeId: target.takeId,
      mirrorDir: target.mirrorDir,
      idleStopSeconds: target.idleStopSeconds,
      maxSeconds: target.maxSeconds,
      checkpointMs: 100,
    ),
  );
}
