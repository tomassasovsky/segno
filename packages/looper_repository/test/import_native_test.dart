@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeAudioDecoder, PumpedNativeEngine;
import 'package:segno_engine/segno_engine.dart' as le;

/// A file through the real decoder and the real engine (SEG-225). Every
/// sample of the file names its frame, so a test sees where each one landed.
void main() {
  group('An import', () {
    /// Two seconds at 48 kHz: one bar at 120 BPM, two at 240.
    const bar = 96000;

    late PumpedNativeEngine engine;
    late StreamController<void> ticks;
    late LooperRepository repository;
    late Timer pump;
    late Directory folder;

    setUp(() {
      folder = Directory.systemTemp.createTempSync('segno_import');
      engine = PumpedNativeEngine();
      ticks = StreamController<void>.broadcast(sync: true);
      repository = LooperRepository(
        engine: engine,
        decoder: NativeAudioDecoder(),
        ticker: ticks.stream,
      )..startEngine(const EngineConfig(inputChannels: 1, outputChannels: 2));
      engine.pump(frames: 0);
      // The callback, without moving any playhead.
      pump = Timer.periodic(
        const Duration(milliseconds: 1),
        (_) => engine.pump(frames: 0),
      );
    });

    tearDown(() async {
      pump.cancel();
      await repository.dispose();
      await ticks.close();
      folder.deleteSync(recursive: true);
    });

    double left(int frame) => (frame + 1) / 262144;

    /// A 32-bit float stereo WAV at 48 kHz, the right side minus the left.
    Future<TrackImportFile> file(int frames) async {
      final data = ByteData(44 + frames * 8);
      void text(int at, String text) {
        for (final (i, unit) in text.codeUnits.indexed) {
          data.setUint8(at + i, unit);
        }
      }

      text(0, 'RIFF');
      text(8, 'WAVEfmt ');
      text(36, 'data');
      data
        ..setUint32(4, 36 + frames * 8, Endian.little)
        ..setUint32(16, 16, Endian.little)
        ..setUint16(20, 3, Endian.little)
        ..setUint16(22, 2, Endian.little)
        ..setUint32(24, 48000, Endian.little)
        ..setUint32(28, 48000 * 8, Endian.little)
        ..setUint16(32, 8, Endian.little)
        ..setUint16(34, 32, Endian.little)
        ..setUint32(40, frames * 8, Endian.little);
      for (var f = 0; f < frames; f++) {
        data
          ..setFloat32(44 + f * 8, left(f), Endian.little)
          ..setFloat32(48 + f * 8, -left(f), Endian.little);
      }
      final path = '${folder.path}/$frames.wav';
      File(path).writeAsBytesSync(data.buffer.asUint8List());
      return (await repository.probeImport(path)).file!;
    }

    Future<TrackImportOutcome> load(
      int frames, {
      int track = 1,
      TrackImportTiming timing = const UnchangedTiming(),
    }) async {
      final source = await file(frames);
      return await repository.importIntoTrack(source, timing, track: track);
    }

    void use(le.LooperMode mode) {
      expect(engine.setLooperMode(mode), equals(le.EngineResult.ok));
      engine.pump(frames: 0);
    }

    void holdTake(int frames, {double? bpm}) {
      if (bpm != null) engine.setTempo(bpm);
      engine.importTrack(0, Float32List(frames)..fillRange(0, frames, 0.25));
      final shared =
          engine.snapshot().looperMode != le.LooperMode.free &&
          engine.snapshot().looperMode != le.LooperMode.song;
      engine
        ..commitSession(shared ? frames : 0, loopBeats: 0)
        ..pump(frames: 0);
    }

    /// The file's [frames], then silence up to [length].
    void expectTake(int frames, int length, {int track = 1}) {
      final sides = [
        engine.exportTrackLane(track, 0),
        engine.exportTrackLane(track, 1),
      ];
      // A file that ends inside its span fades out over its last 10 ms.
      final exact = frames == length ? frames : frames - 480;
      for (final (lane, samples) in sides.indexed) {
        final sign = lane == 0 ? 1 : -1;
        expect(samples, hasLength(length));
        expect(
          Iterable<int>.generate(exact)
              .where((f) => samples[f] != sign * left(f)),
          isEmpty,
        );
        expect(samples.skip(frames).where((s) => s != 0), isEmpty);
      }
    }

    test('lands stopped as the loop of an empty rig, in every mode', () async {
      for (final mode in le.LooperMode.values) {
        use(mode);

        expect(await load(bar), equals(const TrackImportLanded()));

        expect(
          engine.snapshot().tracks[1].state,
          equals(le.TrackState.stopped),
          reason: '$mode',
        );
        expectTake(bar, bar);
        expect(repository.undo(channel: 1), equals(EngineResult.ok));
        await repository.settleBounce();
      }
    });

    test('derives the tempo nearest 120 BPM without a bar count', () async {
      await load(bar);

      expect(engine.snapshot().tempoBpm, equals(120));
    });

    test('takes its tempo from the bars in the file', () async {
      final outcome = await load(bar, timing: const FileTempoTiming(bars: 2));

      expect(outcome, equals(const TrackImportLanded()));
      expect(engine.snapshot().tempoBpm, equals(240));
    });

    test('takes the span that checkImport promised beside a take', () async {
      for (final (mode, frames) in [
        (le.LooperMode.multi, bar ~/ 3),
        (le.LooperMode.sync, bar ~/ 3),
        (le.LooperMode.sync, bar + 1000),
        (le.LooperMode.band, bar * 3),
        (le.LooperMode.free, bar ~/ 3),
        (le.LooperMode.song, bar * 3),
      ]) {
        use(mode);
        holdTake(bar);
        final source = await file(frames);
        final check = repository.checkImport(
          source,
          const UnchangedTiming(),
          track: 1,
        );

        expect(
          await repository.importIntoTrack(
            source,
            const UnchangedTiming(),
            track: 1,
          ),
          equals(const TrackImportLanded()),
          reason: '$mode, $frames frames',
        );
        expectTake(frames, check.frames);
        await repository.applySession(const SessionRig());
      }
    });

    test('adapted, is its bars long at the tempo that was set', () async {
      for (final mode in le.LooperMode.values) {
        use(mode);
        engine
          ..setTempo(96)
          ..pump(frames: 0);

        expect(
          await load(bar, timing: const AdaptTiming(bars: 1)),
          equals(const TrackImportLanded()),
          reason: '$mode',
        );

        // Four beats at 96 BPM, and the tempo stays the player's.
        expect(engine.exportTrackLane(1, 0), hasLength(120000));
        expect(engine.snapshot().tempoBpm, equals(96));
        expect(engine.snapshot().tempoSource, equals(le.TempoSource.manual));
        await repository.applySession(const SessionRig());
      }
    });

    test('adapted, keeps the tempo an undone take left behind', () async {
      const beat = 28800; // at 100 BPM
      engine
        ..record()
        ..pump(frames: 4 * beat)
        ..record()
        ..pump(frames: 0);
      await pumpEventQueue();
      expect(repository.undo(), equals(EngineResult.ok));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.snapshot().tracks[0].state, equals(le.TrackState.empty));
      expect(engine.snapshot().tempoBpm, closeTo(100, 0.01));
      expect(engine.snapshot().tempoSource, equals(le.TempoSource.derived));

      expect(
        await load(3 * bar, track: 0, timing: const AdaptTiming(bars: 3)),
        equals(const TrackImportLanded()),
      );

      // By its length alone it would read as four bars at 133 BPM.
      expect(engine.exportTrackLane(0, 0), hasLength(12 * beat));
      expect(engine.snapshot().tempoBpm, closeTo(100, 0.01));
      expect(engine.snapshot().loopBeats, equals(12));
    });

    test('adapted, falls on the beats of the loop it joins', () async {
      const loop = 2 * 84210; // two bars near 114 BPM
      for (final (mode, length) in [
        (le.LooperMode.multi, loop),
        (le.LooperMode.sync, loop ~/ 2),
      ]) {
        use(mode);
        engine
          ..setTempo(114)
          ..importTrack(0, Float32List(loop)..fillRange(0, loop, 0.25))
          ..commitSession(loop, loopBeats: 8)
          ..pump(frames: 0);

        expect(
          await load(bar, timing: const AdaptTiming(bars: 1)),
          equals(const TrackImportLanded()),
          reason: '$mode',
        );

        final take = engine.exportTrackLane(1, 0);
        expect(take, hasLength(length));
        // All of the file is in its bar: the middle of one is the middle of
        // the other, as closely as a stretch keeps a level this slow. What
        // follows in Multi is silence.
        expect(take[loop ~/ 4], closeTo(left(bar ~/ 2), 0.0175));
        expect(take.skip(loop ~/ 2).where((s) => s != 0), isEmpty);
        await repository.applySession(const SessionRig());
      }
    });

    test('in Sync is counted from the take that is left', () async {
      use(le.LooperMode.sync);
      engine
        ..importTrack(0, Float32List(bar)..fillRange(0, bar, 0.25))
        ..importTrack(1, Float32List(bar * 2)..fillRange(0, bar * 2, 0.25))
        ..commitSession(bar, loopBeats: 0)
        ..pump(frames: 0)
        ..clear()
        ..pump(frames: 0);
      expect(engine.snapshot().tracks[0].state, equals(le.TrackState.empty));
      expect(engine.snapshot().masterLengthFrames, equals(bar));

      // Half a loop holds it, and is a quarter of the take that is left.
      expect(await load(bar ~/ 3, track: 2), equals(const TrackImportLanded()));

      expectTake(bar ~/ 3, bar, track: 2);
    });

    test('loses only the end its conversion left over the loop', () async {
      holdTake(bar);

      expect(await load(bar + 48), equals(const TrackImportLanded()));

      expectTake(bar, bar);
    });

    test('changes nothing when it is refused', () async {
      holdTake(bar, bpm: 120);
      final before = engine.snapshot();

      expect(
        await load(bar + 1000),
        equals(const TrackImportRefused(TrackImportRefusal.longerThanLoop)),
      );

      final after = engine.snapshot();
      expect(after.tracks, equals(before.tracks));
      expect(after.tempoBpm, equals(before.tempoBpm));
      expect(repository.laneCount(1), equals(1));
    });

    test('is undone to an empty track and redone to the same take', () async {
      await repository.settleMixSettings(); // the start's own
      expect(repository.setVolume(0.5, channel: 1), equals(EngineResult.ok));
      await repository.settleMixSettings();
      await load(bar);

      expect(repository.undo(channel: 1), equals(EngineResult.ok));
      await repository.settleBounce();
      expect(engine.snapshot().tracks[1].state, equals(le.TrackState.empty));
      expect(repository.trackLevels[1], equals(0.5));

      expect(repository.redo(channel: 1), equals(EngineResult.ok));
      await repository.settleBounce();
      expectTake(bar, bar);
      expect(engine.snapshot().tracks[1].volume, equals(0.5));
    });

    test('keeps what the player changed since, through its Undo', () async {
      await repository.settleMixSettings(); // the start's own
      await load(bar);
      expect(repository.setVolume(0.5, channel: 1), equals(EngineResult.ok));
      expect(
        repository.setTrackEffects(
          channel: 1,
          effects: [BuiltInEffect(type: TrackEffectType.drive)],
        ),
        equals(EngineResult.ok),
      );
      await repository.settleMixSettings();

      for (final step in [repository.undo, repository.redo]) {
        expect(step(channel: 1), equals(EngineResult.ok));
        await repository.settleBounce();
        expect(engine.snapshot().tracks[1].volume, equals(0.5));
        expect(repository.trackLevels[1], equals(0.5));
        expect(repository.trackEffects(1), hasLength(1));
      }
      expectTake(bar, bar);
    });

    group('undone, then redone,', () {
      setUp(() async {
        await repository.settleMixSettings(); // the start's own
        await load(bar);
        expect(repository.undo(channel: 1), equals(EngineResult.ok));
        await repository.settleBounce();
      });

      Future<List<(int, int)>> redone() async {
        await repository.settleMixSettings();
        expect(repository.redo(channel: 1), equals(EngineResult.ok));
        await repository.settleBounce();
        expectTake(bar, bar);
        return [
          for (final lane in engine.snapshot().tracks[1].lanes.take(2))
            (lane.inputChannel, lane.outputMask),
        ];
      }

      test('has a new input and output on both sides', () async {
        final mix = repository.mixSettingsSnapshot;
        final moved = repository.prepareTrackOutput(mix, channel: 1, mask: 1)!;
        expect(
          repository.applyMixSettings(
            moved.copyWith(laneInputs: {...moved.laneInputs, (1, 0): 1}),
          ),
          equals(EngineResult.ok),
        );

        expect(await redone(), equals([(1, 1), (1, 1)]));
      });

      test('plays both sides once the track has a second input', () async {
        final mix = repository.mixSettingsSnapshot;
        final input = mix.laneInputs[(1, 0)] ?? 0;
        final output = mix.laneOutputs[(1, 0)] ?? 3;
        expect(
          repository.applyMixSettings(mix.withRecordingInput(1, input + 1)!),
          equals(EngineResult.ok),
        );

        expect(await redone(), equals([(input, output), (input + 1, output)]));
      });
    });
  });
}
