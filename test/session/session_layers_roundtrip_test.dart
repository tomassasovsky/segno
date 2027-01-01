@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/one_shot.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/session/session_mapping.dart';
import 'package:segno_engine/segno_engine.dart'
    show HeldImage, NativeAudioDecoder, PumpedNativeEngine;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

/// End-to-end overdub-layer round-trip against the REAL native engine
/// (device-free pump): record a take, stack overdub passes (and undo some),
/// SAVE, wipe the rig, LOAD, and assert the full history is restored — the same
/// undo/redo depths, byte-identical per-layer audio, and working undo/redo.
/// Acceptance criterion of the session overdub-fidelity plan (part 4).
///
/// Save-capture and load-apply go through the SAME bloc-layer mapping the
/// SessionCubit uses (session_mapping.dart).
///
void main() {
  late PumpedNativeEngine engine;
  late LooperRepository looper;
  late SessionRepository session;
  late Directory tempDir;
  late StreamController<void> ticker;
  late StreamSubscription<LooperState> subscription;
  Timer? pumpDriver;

  const loopFrames = 256;
  const poll = Duration(milliseconds: 1);

  setUp(() async {
    engine = PumpedNativeEngine();
    final pollingStarted = Completer<void>();
    ticker = StreamController<void>.broadcast(
      sync: true,
      onListen: pollingStarted.complete,
    );
    looper =
        LooperRepository(
          engine: engine,
          decoder: NativeAudioDecoder(),
          ticker: ticker.stream,
        )..startEngine(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 200000,
          ),
        );
    subscription = looper.looperState.listen((_) {});
    // looperState yields its cached state before attaching the live stream.
    await pollingStarted.future;
    expect(looper.record(), EngineResult.notReady);
    engine.pump(frames: 0);
    expect(await looper.settleMixSettings(), EngineResult.ok);
    session = SessionRepository(
      guards: GuardRegistry(),
      engine: engine,
      syncDirectory: (_) {},
    );
    tempDir = Directory.systemTemp.createTempSync('segno_layers_session');
    pumpDriver = Timer.periodic(poll, (_) => engine.pump(frames: 0));
  });

  tearDown(() async {
    pumpDriver?.cancel();
    await subscription.cancel();
    await looper.dispose();
    await ticker.close();
    tempDir.deleteSync(recursive: true);
  });

  // Pumps real frames until the punch-out fade tail retires — an overdub layer
  // in flight would race a capture (save's own settle wait needs this too).
  void settle() {
    for (var k = 0; k < 128; k++) {
      if (!engine.snapshot().tracks.first.layerInFlight) return;
      engine.pump(frames: loopFrames);
    }
    // A stuck fade should fail HERE (clear cause) rather than as a downstream
    // byte mismatch after capturing a mid-fade buffer.
    expect(
      engine.snapshot().tracks.first.layerInFlight,
      isFalse,
      reason: 'punch-out fade never settled',
    );
  }

  // Records a base loop of [base], then [overdubs] passes each adding [step],
  // then [undos] undo taps — leaving a track with undo + redo history.
  void buildTake({
    required double base,
    required int overdubs,
    required int undos,
    double step = 0.1,
  }) {
    expect(looper.record(), EngineResult.ok);
    engine.pump(frames: loopFrames, input: base);
    expect(looper.record(), EngineResult.ok); // finalize -> playing
    engine.pump(frames: 0);
    // Observe the already-published take image before starting another pass.
    // A live subscription keeps repository polling active; the synchronous
    // ticker confirms metadata without advancing native audio or wall time.
    ticker.add(null);
    for (var p = 0; p < overdubs; p++) {
      expect(
        looper.record(),
        EngineResult.ok,
        reason: 'punch-in pass $p from ${engine.snapshot().tracks.first.state}',
      );
      engine.pump(frames: loopFrames, input: step);
      expect(looper.record(), EngineResult.ok); // punch out
      settle();
      ticker.add(null); // acknowledge this pass's published image
    }
    for (var u = 0; u < undos; u++) {
      looper.undo();
      engine.pump(frames: 0);
    }
  }

  // The full ordinal-ordered layer set of track 0, lane 0 as it stands now.
  List<Float32List> captureLayers() {
    final t = engine.snapshot().tracks.first;
    final total = t.undoDepth + 1 + t.redoDepth;
    return [for (var o = 0; o < total; o++) engine.exportLayer(0, 0, o)];
  }

  Future<void> saveThenLoad(String dir) async {
    await session.save(
      dir,
      chains: chainsFromLooper(
        looper,
        projection: FxChainPersistence(looper: looper),
      ),
      settings: settingsFromLooper(
        looper,
        fade: FadeDurations.defaults,
        recordStart: RecordStartSettings(countInBars: 0, soundStart: false),
        clickMode: looper.sessionTransport.clickMode,
        recordTiming: RecordTimingSnapshot(
          defaultTiming: looper.defaultRecordTiming,
          rememberedDivision: looper.sessionTransport.quantizeDiv,
          trackOverrides: looper.trackRecordTimingOverrides,
          captureLocked: false,
        ),
        recordLength: RecordLengthSnapshot(
          defaultBars: looper.sessionTransport.defaultLengthPresetBars,
          trackOverrides: looper.trackLengthPresetOverrides,
          mode: looper.sessionTransport.looperMode,
          captureLocked: false,
        ),
        clickVolume: 1,
        decay: DecaySnapshot(
          defaultPercent: looper.defaultOverdubDecay,
          trackOverrides: looper.trackOverdubDecayOverrides,
        ),
        oneShot: OneShotSnapshot(
          defaultOneShot: looper.defaultOneShot,
          trackOverrides: looper.trackOneShotOverrides,
        ),
        followTempo: InheritSnapshot(
          defaultValue: looper.defaultFollowTempo,
          trackOverrides: looper.trackFollowTempoOverrides,
        ),
        pitchMode: InheritSnapshot(
          defaultValue: looper.defaultPitchMode,
          trackOverrides: looper.trackPitchModeOverrides,
        ),
        loopQuantize: InheritSnapshot(
          defaultValue: looper.defaultLoopQuantize,
          trackOverrides: looper.trackLoopQuantizeOverrides,
        ),
      ),
    );
    // Wipe to an empty rig so a failed load would be visible, then load back.
    await looper.applySession(const SessionRig(), clearPollInterval: poll);
    engine.pump(frames: 0);
    final bundle = await session.read(dir);
    await looper.applySession(rigFromBundle(bundle), clearPollInterval: poll);
    engine.pump(frames: 0);
  }

  test(
    'a track with overdub history round-trips its layers and undo/redo',
    () async {
      // Base 0.5, two +0.1 overdubs, then one undo → undo 1, redo 1.
      buildTake(base: 0.5, overdubs: 2, undos: 1);
      settle();

      final before = engine.snapshot().tracks.first;
      expect(before.undoDepth, 1);
      expect(before.redoDepth, 1);
      final preLayers = captureLayers();

      await saveThenLoad('${tempDir.path}/history');

      final after = engine.snapshot().tracks.first;
      expect(after.undoDepth, before.undoDepth);
      expect(after.redoDepth, before.redoDepth);

      // Every layer is byte-identical in ordinal order.
      final postLayers = captureLayers();
      expect(postLayers, hasLength(preLayers.length));
      for (var o = 0; o < preLayers.length; o++) {
        expect(postLayers[o], preLayers[o], reason: 'layer $o differs');
      }

      // Undo/redo actually work on the restored stacks.
      expect(looper.undo().isOk, isTrue);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks.first.undoDepth, 0);
      expect(engine.snapshot().tracks.first.redoDepth, 2);
      expect(looper.redo().isOk, isTrue);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks.first.undoDepth, 1);
    },
  );

  test('a take longer than one block of its file comes back whole '
      '(SEG-288)', () async {
    expect(looper.record(), EngineResult.ok);
    // Another level in each part, so that a block out of place shows.
    for (final level in [0.1, 0.2, 0.3, 0.4, 0.5]) {
      engine.pump(frames: 30001, input: level);
    }
    expect(looper.record(), EngineResult.ok);
    // A take this long ends on a beat, a moment after the press.
    for (var k = 0; k < 200; k++) {
      if (engine.snapshot().masterLengthFrames > 0) break;
      engine.pump(frames: loopFrames, input: 0.6);
    }
    ticker.add(null);
    final before = captureLayers();
    expect(before.single, hasLength(greaterThan(2 * HeldImage.blockSamples)));

    await saveThenLoad('${tempDir.path}/blocks');

    expect(captureLayers(), before);
  });

  test("a lane added partway through a track's history survives save and "
      'load, silent in the images before it (SEG-96)', () async {
    // The take and one pass on lane 0, then a second lane and one pass more.
    buildTake(base: 0.5, overdubs: 1, undos: 0);
    looper.setLaneCount(channel: 0, count: 2);
    engine.pump(frames: 0);
    expect(await looper.settleMixSettings(), EngineResult.ok);
    looper.setLaneInput(channel: 0, lane: 1, inputChannel: 0);
    engine.pump(frames: 0);
    expect(await looper.settleMixSettings(), EngineResult.ok);
    ticker.add(null);
    expect(looper.record(), EngineResult.ok);
    engine.pump(frames: loopFrames, input: 0.1);
    expect(looper.record(), EngineResult.ok);
    settle();
    ticker.add(null);

    List<Float32List> images(int lane) {
      final history = engine.exportHistory(0);
      return [
        for (var o = 0; o < history.imageCount; o++)
          engine.exportLayer(0, lane, o),
      ];
    }

    double peak(Float32List pcm) => pcm.fold(0, (a, b) => max(a, b.abs()));

    final before = [images(0), images(1)];
    expect(before[1], hasLength(before[0].length));
    expect(peak(before[1].first), 0);
    expect(peak(before[1].last), closeTo(0.1, 1e-3));

    await saveThenLoad('${tempDir.path}/late_lane');

    expect(engine.snapshot().tracks.first.lanes, hasLength(2));
    expect([images(0), images(1)], before);

    // Undo takes the added lane's pass away and Redo brings it back.
    final undoDepth = engine.snapshot().tracks.first.undoDepth;
    for (var u = 0; u < undoDepth; u++) {
      expect(looper.undo().isOk, isTrue);
      engine.pump(frames: 0);
    }
    expect(peak(engine.exportLayer(0, 1, 0)), 0);
    for (var u = 0; u < undoDepth; u++) {
      expect(looper.redo().isOk, isTrue);
      engine.pump(frames: 0);
    }
    expect(engine.exportLayer(0, 1, undoDepth), before[1].last);
  });

  test('a take of several loops keeps the lap it was played on through save '
      'and load (#854)', () async {
    // Multi holds every take to one loop; Sync keeps a take of two.
    expect(looper.setLooperMode(LooperMode.sync), EngineResult.ok);
    engine.pump(frames: 0);
    expect(looper.record(), EngineResult.ok);
    engine.pump(frames: loopFrames, input: 0.25);
    expect(looper.record(), EngineResult.ok); // the one-loop primary
    engine.pump(frames: loopFrames - 8); // into the primary's second lap
    // Sync arms the take for the primary's next top.
    expect(looper.record(channel: 1), EngineResult.ok);
    engine.pump(frames: 8);
    for (var lap = 0; lap < 2; lap++) {
      engine.pump(frames: loopFrames, input: 0.75);
    }
    expect(looper.record(channel: 1), EngineResult.ok);
    engine.pump(frames: 0);
    final before = engine.snapshot().tracks[1];
    expect(before.multiple, greaterThan(1));
    expect(before.anchorLap, 1);

    await saveThenLoad('${tempDir.path}/anchor');

    final after = engine.snapshot().tracks[1];
    expect(after.multiple, before.multiple);
    expect(after.anchorLap, 1);
  });

  test('a take keeps the input it was captured from through save and load, '
      "apart from its lane's input setting (#1678)", () async {
    expect(looper.record(), EngineResult.ok);
    engine.pump(frames: loopFrames, input: 0.25);
    expect(looper.record(), EngineResult.ok);
    engine.pump(frames: 0);
    ticker.add(null); // observe the published take image
    expect(looper.state.tracks[0].lanes[0].recordedInput, 0);
    // The next take would record nothing; this one still came from 0.
    expect(
      looper.setLaneInput(channel: 0, lane: 0, inputChannel: -1),
      EngineResult.ok,
    );

    await saveThenLoad('${tempDir.path}/recorded_input');
    ticker.add(null);

    final lane = looper.state.tracks[0].lanes[0];
    expect(lane.hasContent, isTrue);
    expect(lane.recordedInput, 0);
    expect(looper.state.laneInputs[(0, 0)], -1);
  });

  test(
    'fuzz: random overdub/undo histories all round-trip identically',
    () async {
      // Seeded for reproducibility; on failure the shape is in each reason.
      final rng = Random(0xC0FFEE);
      for (var iter = 0; iter < 24; iter++) {
        final overdubs = rng.nextInt(5); // 0..4 passes
        final undos = overdubs == 0 ? 0 : rng.nextInt(overdubs + 1);
        final base = 0.2 + rng.nextDouble() * 0.5;

        // Fresh track each iteration.
        looper.clear();
        engine.pump(frames: 0);
        await looper.applySession(const SessionRig(), clearPollInterval: poll);
        engine.pump(frames: 0);

        buildTake(base: base, overdubs: overdubs, undos: undos);
        settle();

        final before = engine.snapshot().tracks.first;
        final reason = 'seed shape overdubs=$overdubs undos=$undos iter=$iter';
        expect(before.undoDepth, overdubs - undos, reason: reason);
        expect(before.redoDepth, undos, reason: reason);
        final preLayers = captureLayers();

        await saveThenLoad('${tempDir.path}/fuzz$iter');

        final after = engine.snapshot().tracks.first;
        expect(after.undoDepth, before.undoDepth, reason: reason);
        expect(after.redoDepth, before.redoDepth, reason: reason);
        final postLayers = captureLayers();
        expect(postLayers, hasLength(preLayers.length), reason: reason);
        for (var o = 0; o < preLayers.length; o++) {
          expect(postLayers[o], preLayers[o], reason: '$reason layer $o');
        }

        // Functionally exercise the restored stacks (not just their depths): a
        // rebuild that wired pool slots to the wrong ordinal would keep bytes
        // identical yet break navigation. Undo (or redo) once and assert the
        // depth actually shifts.
        if (after.undoDepth > 0) {
          expect(looper.undo().isOk, isTrue, reason: reason);
          engine.pump(frames: 0);
          expect(
            engine.snapshot().tracks.first.undoDepth,
            after.undoDepth - 1,
            reason: '$reason undo',
          );
        } else if (after.redoDepth > 0) {
          expect(looper.redo().isOk, isTrue, reason: reason);
          engine.pump(frames: 0);
          expect(
            engine.snapshot().tracks.first.redoDepth,
            after.redoDepth - 1,
            reason: '$reason redo',
          );
        }
      }
    },
  );
  test(
    'the session fingerprint follows every audio write on the real engine',
    () async {
      String fingerprint() =>
          session.fingerprint(settings: const SessionSettings());

      buildTake(base: 0.5, overdubs: 0, undos: 0);
      settle();
      final taken = fingerprint();
      engine.pump(frames: loopFrames);
      expect(fingerprint(), taken, reason: 'playing back writes nothing');

      expect(looper.record(), EngineResult.ok);
      engine.pump(frames: loopFrames, input: 0.1);
      expect(looper.record(), EngineResult.ok);
      settle();
      final overdubbed = fingerprint();
      expect(overdubbed, isNot(taken), reason: 'an overdub is a write');

      looper.undo();
      engine.pump(frames: 0);
      expect(fingerprint(), isNot(overdubbed), reason: 'an undo is a write');
    },
  );

  test('an imported file survives save and load (SEG-225)', () async {
    // Mono, 16 bits, 48 kHz: a header and a ramp.
    final wav = ByteData(44 + 2 * 24000)
      ..setUint32(0, 0x52494646) // RIFF
      ..setUint32(4, 36 + 2 * 24000, Endian.little)
      ..setUint32(8, 0x57415645) // WAVE
      ..setUint32(12, 0x666d7420) // fmt
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, 48000, Endian.little)
      ..setUint32(28, 96000, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(36, 0x64617461) // data
      ..setUint32(40, 2 * 24000, Endian.little);
    for (var f = 0; f < 24000; f++) {
      wav.setInt16(44 + 2 * f, f, Endian.little);
    }
    final path = '${tempDir.path}/loop.wav';
    File(path).writeAsBytesSync(wav.buffer.asUint8List());
    final source = (await looper.probeImport(path)).file!;
    // One bar in half a second is 480 BPM, so the take has no tempo.
    expect(
      await looper.importIntoTrack(source, const UnchangedTiming(), track: 0),
      const TrackImportLanded(),
    );
    ticker.add(null);
    final before = [
      for (var lane = 0; lane < 2; lane++) engine.exportTrackLane(0, lane),
    ];
    expect(before.first, hasLength(24000));
    expect(before.first[12000], isNot(0));

    await saveThenLoad('${tempDir.path}/import');

    expect(looper.laneCount(0), 2);
    for (var lane = 0; lane < 2; lane++) {
      expect(engine.exportTrackLane(0, lane), before[lane]);
    }
  });
}
