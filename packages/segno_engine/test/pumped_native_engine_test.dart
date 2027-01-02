@Tags(['fuzz'])
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    show
        LE_COUNT_IN_MAX_BARS,
        LE_LENGTH_PRESET_MAX_BARS,
        LE_MAX_GAIN,
        LE_MAX_LANES;

/// Gives lane 0 of track 0 its image at [ordinal] in two blocks.
EngineResult importLayer(
  AudioEngine engine,
  int ordinal,
  Float32List pcm, {
  bool heard = false,
}) {
  final begun = engine.beginLayer(
    0,
    0,
    ordinal,
    frames: heard ? pcm.length ~/ 2 : pcm.length,
    heard: heard,
  );
  if (!begun.isOk) return begun;
  final half = pcm.length ~/ 4 * 2;
  for (final block in [
    Float32List.sublistView(pcm, 0, half),
    Float32List.sublistView(pcm, half),
  ]) {
    final written = engine.writeLayer(0, 0, ordinal, block, heard: heard);
    if (!written.isOk) return written;
  }
  return EngineResult.ok;
}

/// Drives the REAL native engine through the device-free pump: configure (no
/// device), record a loop by pumping blocks, and read the snapshot back —
/// the foundation the app-level sequence fuzzer builds on.
void main() {
  /// Completes once every file of the take [engine] stopped is written.
  Future<void> saved(PumpedNativeEngine engine) async {
    while (engine.snapshot().isPerfSaving) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  test(
    'atomic FX recipe crosses FFI with power channels and application identity',
    () {
      final engine = PumpedNativeEngine();
      addTearDown(engine.dispose);
      engine
        ..start(
          const EngineConfig(
            inputChannels: 1,
            outputChannels: 2,
            maxLoopFrames: 1000,
          ),
        )
        ..setMonitorInputEnabled(input: 0, enabled: true)
        ..setMonitorInputOutput(input: 0, mask: 3)
        ..pump(frames: 0);
      final recipe = FxRecipe(
        slots: [
          FxRecipeSlot(
            type: TrackEffectType.drive,
            params: [0, 1],
            channels: const FxChannels(
              output: FxChannelOutput.mono,
              placement: -1,
              level: .5,
            ),
          ),
        ],
      );
      expect(
        engine.setFxRecipe(owner: FxOwner.monitor, recipe: recipe, revision: 7),
        EngineResult.ok,
      );
      expect(engine.fxRecipeRevision(owner: FxOwner.monitor), 0);
      expect(
        engine.setMonitorInputFxParam(input: 0, index: 0, param: 1, value: .1),
        EngineResult.invalid,
      );
      engine.pump(input: .2);
      expect(engine.fxRecipeRevision(owner: FxOwner.monitor), 7);
      // tanh(.2) * .5, then the instance's mono pan hard left.
      expect(engine.snapshot().outputPeaks[0], closeTo(.0986876601, 1e-6));
      expect(engine.snapshot().outputPeaks[1], 0);
      expect(engine.preparePlugin(pluginId: 'missing-test-plugin'), isNull);
      engine.pump(frames: 64, input: .2);
      expect(engine.snapshot().outputPeaks[0], closeTo(.0986876601, 1e-6));
    },
  );

  test('a rack edge crosses FFI: the rack level lands after a passthrough last '
      'entry, and an all-off rack is dry', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine
      ..start(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 2,
          maxLoopFrames: 1000,
        ),
      )
      ..setMonitorInputEnabled(input: 0, enabled: true)
      ..setMonitorInputOutput(input: 0, mask: 3)
      ..pump(frames: 0);
    FxRecipe rack({required bool on}) => FxRecipe(
      slots: [
        FxRecipeSlot(
          type: TrackEffectType.drive,
          params: [0, 1],
          enabled: on,
          rack: FxRackEdge.first,
        ),
        FxRecipeSlot(
          type: TrackEffectType.none,
          enabled: on,
          channels: const FxChannels(level: .5),
          rack: FxRackEdge.last,
        ),
      ],
    );
    expect(
      engine.setFxRecipe(
        owner: FxOwner.monitor,
        recipe: rack(on: true),
        revision: 8,
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 2048, input: .2);
    // tanh(.2) * .5: the level rides an entry with no effect of its own.
    expect(engine.snapshot().outputPeaks[0], closeTo(.0986876601, 1e-6));
    expect(
      engine.setFxRecipe(
        owner: FxOwner.monitor,
        recipe: rack(on: false),
        revision: 9,
      ),
      EngineResult.ok,
    );
    engine
      ..pump(frames: 2048, input: .2)
      ..pump(frames: 64, input: .2);
    expect(engine.snapshot().outputPeaks[0], closeTo(.2, 1e-7));
  });

  test('record recipe and independent track gain cross FFI '
      'without changing originals', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine
      ..start(
        const EngineConfig(
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 1000,
        ),
      )
      ..pump(frames: 0);
    expect(
      engine.setMix(
        EngineMixSettings(
          revision: 1,
          lanes: const {(0, 0): (gain: .25, pan: 0)},
          trackLevels: const {0: .75},
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(
      engine.recordWithImage(
        RecordImage(
          revision: 9,
          lanes: const {0: (gain: 1, pan: 0)},
          laneFx: {
            0: FxRecipe(
              preCount: 1,
              slots: [
                FxRecipeSlot(type: TrackEffectType.drive, params: [0, .5]),
              ],
            ),
          },
        ),
      ),
      EngineResult.ok,
    );
    engine.pump(frames: 64, input: .2);
    expect(engine.snapshot().tracks[0].imageRevision, 9);
    expect(engine.record(), EngineResult.ok);
    engine
      ..pump()
      ..pump(frames: 64);
    // tanh(.2 * .25) * .5 * .75; the track fader is outside part Pre.
    expect(engine.snapshot().outputPeaks[0], closeTo(.0187343906, 1e-6));
    expect(engine.snapshot().tracks[0].volume, .75);
    expect(engine.snapshot().tracks[0].lanes[0].volume, .25);
    expect(engine.exportTrack(0), everyElement(closeTo(.2, 1e-6)));
  });

  test('bounded preset vectors cross FFI and publish only accepted values', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine
      ..start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 800000,
        ),
      )
      ..pump(frames: 0);
    final count = engine.snapshot().tracks.length;
    final bars = List.filled(count, 1)..[0] = 2;
    expect(
      engine.setLooperModeWithPresets(LooperMode.free, bars),
      EngineResult.ok,
    );
    bars[0] = 0;
    expect(engine.commandsSettled, isFalse);
    engine.pump(frames: 0);
    expect(engine.commandsSettled, isTrue);
    expect(engine.snapshot().looperMode, LooperMode.free);
    expect(engine.snapshot().tracks.first.lengthPresetBars, 2);
    expect(engine.setTrackLengthPresets([1]), EngineResult.invalid);
    expect(
      engine.setTrackLengthPresets(List.filled(count, 0x100000001)),
      EngineResult.invalid,
    );
    expect(engine.setTimeSignature(15, 8), EngineResult.ok);
    expect(
      engine.setTrackLengthPresets(List.filled(count, 1)),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(engine.commandsSettled, isTrue);
    // The preceding signature made the pending vector exceed capacity.
    expect(engine.snapshot().tracks.first.lengthPresetBars, 2);
    expect(
      engine.setTrackLengthPresets(List.filled(count, 0)),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(
      engine.snapshot().tracks.every((track) => track.lengthPresetBars == 0),
      isTrue,
    );
  });

  test(
    'atomic routing preserves high physical bits and activates after ack',
    () {
      final engine = PumpedNativeEngine();
      addTearDown(engine.dispose);
      engine
        ..start(
          const EngineConfig(
            inputChannels: 2,
            outputChannels: 2,
            maxLoopFrames: 64,
          ),
        )
        ..pump(frames: 0);
      final edit = EngineMixSettings(
        revision: 91,
        laneCounts: const {7: 8},
        laneInputs: const {(7, 7): 31, (7, 0): -1},
        laneOutputs: {
          for (var lane = 0; lane < 8; lane++) (7, lane): 0x80000001,
        },
      );
      expect(engine.setMix(edit), EngineResult.ok);
      expect(engine.snapshot().mixRevision, 0);
      expect(engine.snapshot().tracks[7].laneCount, 1);
      engine.pump(frames: 0);
      final published = engine.snapshot();
      expect(published.mixRevision, 91);
      expect(published.tracks[7].laneCount, 8);
      expect(published.tracks[7].lanes[7].inputChannel, 31);
      expect(published.tracks[7].lanes[0].inputChannel, -1);
      expect(
        published.tracks[7].lanes.map((lane) => lane.outputMask),
        everyElement(0x80000001),
      );
      expect(engine.setLaneCount(channel: 7, count: 2), EngineResult.ok);
      expect(engine.snapshot().tracks[7].laneCount, 8);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[7].laneCount, 2);
      expect(engine.snapshot().mixRevision, 91);
    },
  );

  test('queued tempo and Once publish only after the callback settles', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine
      ..start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      )
      ..pump(frames: 0);
    expect(engine.commandsSettled, isTrue);
    expect(engine.setTempo(97.5), EngineResult.ok);
    expect(engine.setOneShotMask(channels: 5, oneShot: true), EngineResult.ok);
    expect(engine.commandsSettled, isFalse);
    engine.pump(frames: 0);
    expect(engine.commandsSettled, isTrue);
    final snapshot = engine.snapshot();
    expect(snapshot.tempoBpm, 97.5);
    expect(snapshot.tracks[0].oneShot, isTrue);
    expect(snapshot.tracks[1].oneShot, isFalse);
    expect(snapshot.tracks[2].oneShot, isTrue);
    expect(
      engine.setOneShotMask(channels: 0, oneShot: false),
      EngineResult.invalid,
    );
    expect(
      engine.setOneShotMask(channels: 256, oneShot: false),
      EngineResult.invalid,
    );
  });

  test('mix acknowledgment and signal meters survive pumped snapshots', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    expect(
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );
    expect(
      engine.setMonitorInputEnabled(input: 0, enabled: true),
      EngineResult.ok,
    );
    expect(
      engine.setMix(
        EngineMixSettings(
          revision: 42,
          monitors: const {0: (gain: 0.5, pan: 0)},
        ),
      ),
      EngineResult.ok,
    );
    expect(engine.commandsSettled, isFalse);
    expect(engine.snapshot().mixRevision, 0);
    engine.pump(frames: 256, input: 0.5);
    expect(engine.commandsSettled, isTrue);
    final snapshot = engine.snapshot();
    expect(snapshot.mixRevision, 42);
    expect(snapshot.inputPeaks.first, closeTo(0.5, 1e-6));
    expect(snapshot.monitorPeaks.first, closeTo(0.25, 1e-6));
    expect(snapshot.outputPeaks.first, closeTo(0.25, 1e-6));
  });

  test('pumped snapshot preserves the native recording defaults', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine
      ..start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      )
      ..setRecordTimingSettings(
        defaultTiming: RecordTiming.loopStart,
        rememberedDivision: GridDivision.off,
        trackOverrides: const {},
        editMask: 1,
      )
      ..setRecordStartSettings(
        countInBars: 0,
        soundStart: true,
        editKind: RecordStartEditKind.sound,
      )
      ..setOverdubFeedback(0.75)
      ..pump(frames: 0);
    final snapshot = engine.snapshot();
    expect(snapshot.quantize, isTrue);
    expect(snapshot.autoRecord, isTrue);
    expect(snapshot.overdubFeedback, 0.75);
  });

  test('session tempo restores exact source and an unset grid through FFI', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine.start(
      const EngineConfig(
        sampleRate: 48000,
        inputChannels: 1,
        outputChannels: 1,
        maxLoopFrames: 48000,
      ),
    );
    for (final source in [
      TempoSource.manual,
      TempoSource.tapped,
      TempoSource.derived,
    ]) {
      expect(engine.restoreTempo(bpm: 97.5, source: source), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tempoBpm, 97.5);
      expect(engine.snapshot().tempoSource, source);
    }
    expect(
      engine.restoreTempo(bpm: 0, source: TempoSource.none),
      EngineResult.ok,
    );
    engine.pump(frames: 0);
    expect(engine.snapshot().tempoBpm, 0);
    expect(engine.snapshot().tempoSource, TempoSource.none);
  });

  test('session tempo rejects invalid and pending capture without changes', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine.start(
      const EngineConfig(
        sampleRate: 48000,
        inputChannels: 1,
        outputChannels: 1,
        maxLoopFrames: 48000,
      ),
    );
    for (final bpm in [double.nan, double.infinity, -1.0, 301.0]) {
      expect(
        engine.restoreTempo(bpm: bpm, source: TempoSource.manual),
        EngineResult.invalid,
      );
    }
    expect(
      engine.restoreTempo(bpm: 120, source: TempoSource.external),
      EngineResult.invalid,
    );
    expect(engine.record(), EngineResult.ok);
    expect(
      engine.restoreTempo(bpm: 97.5, source: TempoSource.tapped),
      EngineResult.notReady,
    );
    engine.pump(frames: 32, input: 0.5);
    expect(
      engine.restoreTempo(bpm: 0, source: TempoSource.none),
      EngineResult.notReady,
    );
    expect(engine.snapshot().tracks.first.state, TrackState.recording);
  });

  test('clear tempo unsets an empty rig and is refused under a take', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine.start(
      const EngineConfig(
        sampleRate: 48000,
        inputChannels: 1,
        outputChannels: 1,
        maxLoopFrames: 48000,
      ),
    );
    expect(engine.setTempo(97.5), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.clearTempo(), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.snapshot().tempoBpm, 0);
    expect(engine.snapshot().tempoSource, TempoSource.none);

    expect(engine.setTempo(120), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.record(), EngineResult.ok);
    engine.pump(frames: 32, input: 0.5);
    expect(engine.snapshot().tracks.first.state, TrackState.recording);
    expect(engine.clearTempo(), EngineResult.notReady);
    engine.pump(frames: 0);
    expect(engine.snapshot().tempoBpm, 120);
    expect(engine.snapshot().tempoSource, TempoSource.manual);
  });

  test('session tempo checks a disposed handle', () {
    final engine = PumpedNativeEngine()..dispose();
    expect(
      () => engine.restoreTempo(bpm: 0, source: TempoSource.none),
      throwsA(isA<EngineException>()),
    );
  });

  test('records, plays, undoes, and redoes a loop with no audio device', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);

    expect(
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );

    // Define a 256-frame loop of 0.5, then punch one +0.25 dub pass.
    expect(engine.record(), EngineResult.ok);
    engine.pump(frames: 256, input: 0.5);
    expect(engine.record(), EngineResult.ok); // finalize -> PLAYING
    engine.pump(frames: 0);
    var s = engine.snapshot();
    expect(s.isRunning, isTrue); // the pump reports a live "device"
    expect(s.tracks.first.state, TrackState.playing);
    expect(s.tracks.first.lengthFrames, 256);
    expect(s.masterLengthFrames, 256);
    expect(s.primaryTrack, 0);

    expect(engine.record(), EngineResult.ok); // punch in
    engine.pump(frames: 256, input: 0.25); // one full pass
    expect(engine.record(), EngineResult.ok); // punch out
    engine
      ..pump(frames: 0)
      ..pump(frames: 8) // settle the punch envelope
      ..pump(frames: 0); // block update winds the capture session down
    s = engine.snapshot();
    expect(s.tracks.first.undoDepth, 1);

    expect(engine.undo(), EngineResult.ok);
    s = engine.snapshot();
    expect(s.tracks.first.undoDepth, 0);
    expect(s.tracks.first.redoDepth, 1);
    expect(engine.redo(), EngineResult.ok);
    s = engine.snapshot();
    expect(s.tracks.first.redoDepth, 0);
  });

  test('exportTrackLane reads lane 0 through the real FFI', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);

    expect(
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );

    expect(engine.record(), EngineResult.ok);
    engine.pump(frames: 64, input: 0.75);
    expect(engine.record(), EngineResult.ok); // finalize -> PLAYING
    engine.pump(frames: 0);

    final lane0 = engine.exportTrackLane(0, 0);
    expect(lane0.length, 64);
    expect(lane0, everyElement(closeTo(0.75, 1e-6)));

    // Matches the legacy lane-0-only entry point byte-for-byte.
    expect(lane0, engine.exportTrack(0));

    // An unallocated lane on this single-lane track yields an empty export,
    // not an error the Dart layer surfaces. Note this exercises
    // le_engine_get_lane's bounds check over FFI, not
    // le_engine_export_track_lane's own guards — exportTrackLane reads the
    // lane's length first and short-circuits to an empty list before ever
    // calling the native export function once that length is <= 0 (mirrors
    // exportTrack's identical pattern). The native function's own guards are
    // covered directly by test_export_track_lane_multi_lane in
    // test_engine_core.c.
    expect(engine.exportTrackLane(0, 7), isEmpty);
  });

  test('importTrackLane restores multiple lanes through the real FFI', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);

    expect(
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 2,
          outputChannels: 2,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );

    // Reload two lanes from Dart PCM into a fresh, empty track and commit.
    final lane0 = Float32List.fromList(List<double>.filled(64, 0.5));
    final lane1 = Float32List.fromList(List<double>.filled(64, -0.25));
    expect(engine.importTrackLane(0, 0, lane0), EngineResult.ok);
    expect(engine.importTrackLane(0, 1, lane1), EngineResult.ok);
    expect(engine.commitSession(64, loopBeats: 0), EngineResult.ok);
    engine.pump(frames: 0);

    final s = engine.snapshot();
    expect(s.tracks.first.state, TrackState.stopped);
    expect(s.tracks.first.laneCount, 2);
    expect(engine.exportTrackLane(0, 0), everyElement(closeTo(0.5, 1e-6)));
    expect(engine.exportTrackLane(0, 1), everyElement(closeTo(-0.25, 1e-6)));

    // Importing into the now-committed (non-empty) track is rejected.
    expect(engine.importTrackLane(0, 0, lane0), EngineResult.invalid);
  });

  test(
    'pump processes real frames on a 2-channel engine without corruption',
    () {
      final engine = PumpedNativeEngine();
      addTearDown(engine.dispose);

      expect(
        engine.start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 2,
            outputChannels: 2,
            maxLoopFrames: 48000,
          ),
        ),
        EngineResult.ok,
      );

      // Record a real block of nonzero frames (not just frames: 0) on a
      // 2-channel engine — this is the exact path that overflowed the old
      // frames-sized (not frames*channels-sized) native buffers.
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 256, input: 0.5);
      expect(engine.record(), EngineResult.ok); // finalize -> PLAYING
      engine.pump(frames: 0);

      final s = engine.snapshot();
      expect(s.tracks.first.state, TrackState.playing);
      expect(s.tracks.first.lengthFrames, 256);

      // Round-trip through export to confirm the recorded samples are the
      // expected constant, not corrupted/garbage from an undersized buffer.
      final lane0 = engine.exportTrackLane(0, 0);
      expect(lane0.length, 256);
      expect(lane0, everyElement(closeTo(0.5, 1e-6)));
    },
  );

  test('overdub layers round-trip through the real FFI', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);

    expect(
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );

    void settle() {
      for (var k = 0; k < 64; k++) {
        if (!engine.snapshot().tracks.first.layerInFlight) break;
        engine.pump(frames: 256);
      }
    }

    // Base 0.5, two +0.25 overdubs → 1.0 (undoDepth 2); undo once → live 0.75,
    // undoDepth 1, redoDepth 1 — a track with BOTH undo and redo history.
    expect(engine.record(), EngineResult.ok);
    engine.pump(frames: 256, input: 0.5);
    expect(engine.record(), EngineResult.ok); // finalize -> PLAYING
    engine.pump(frames: 0);
    for (var p = 0; p < 2; p++) {
      expect(engine.record(), EngineResult.ok); // punch in
      engine.pump(frames: 256, input: 0.25);
      expect(engine.record(), EngineResult.ok); // punch out
      settle();
    }
    expect(engine.undo(), EngineResult.ok);
    engine.pump(frames: 0);
    var s = engine.snapshot();
    expect(s.tracks.first.undoDepth, 1);
    expect(s.tracks.first.redoDepth, 1);

    // Export the timeline: 0 = undo (0.5), 1 = live (0.75), 2 = redo (1.0).
    final l0 = engine.exportLayer(0, 0, 0);
    final l1 = engine.exportLayer(0, 0, 1);
    final l2 = engine.exportLayer(0, 0, 2);
    // A refused size query (here an ordinal past the images; in a save, a
    // slot shorter than its image) throws instead of exporting nothing.
    expect(() => engine.exportLayer(0, 0, 3), throwsStateError);
    expect(l0, everyElement(closeTo(0.5, 1e-6)));
    expect(l1, everyElement(closeTo(0.75, 1e-6)));
    expect(l2, everyElement(closeTo(1.0, 1e-6)));
    final history = engine.exportHistory(0);
    expect(
      history,
      const TrackHistory([
        HistoryEntry(HistoryKind.layer),
        HistoryEntry(HistoryKind.layer),
      ], undoCount: 1),
    );
    expect(history.imageCount, 3);

    // Rebuild the track from the exported layers and commit.
    expect(engine.releaseLoops(), EngineResult.invalid); // a take is there
    expect(engine.clear(), EngineResult.ok);
    var released = EngineResult.notReady;
    for (var i = 0; i < 8 && !released.isOk; i++) {
      engine.pump(frames: 0);
      released = engine.releaseLoops();
    }
    expect(released, EngineResult.ok);
    expect(importLayer(engine, 0, l0), EngineResult.ok);
    expect(importLayer(engine, 1, l1), EngineResult.ok);
    expect(importLayer(engine, 2, l2), EngineResult.ok);
    expect(
      engine.finalizeHistory(
        0,
        history,
        imageLengths: [l0.length, l1.length, l2.length],
      ),
      EngineResult.ok,
    );
    expect(engine.commitSession(256, loopBeats: 0), EngineResult.ok);
    engine.pump(frames: 0);

    s = engine.snapshot();
    expect(s.tracks.first.state, TrackState.stopped);
    expect(s.tracks.first.undoDepth, 1);
    expect(s.tracks.first.redoDepth, 1);

    // Both restored stacks work: undo peels to 0.5, then redo climbs to the
    // reconstructed redo snapshot (1.0).
    expect(engine.undo(), EngineResult.ok);
    engine.pump(frames: 0);
    s = engine.snapshot();
    expect(s.tracks.first.undoDepth, 0);
    expect(s.tracks.first.redoDepth, 2);
    // Redo twice climbs to the reconstructed redo snapshot (1.0).
    expect(engine.redo(), EngineResult.ok);
    engine.pump(frames: 0);
    expect(engine.redo(), EngineResult.ok);
    engine.pump(frames: 0);
    final live = engine.snapshot().tracks.first.undoDepth; // live ordinal
    expect(engine.exportLayer(0, 0, live), everyElement(closeTo(1.0, 1e-6)));
  });

  test('heard images round-trip through the real FFI (#1713)', () {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);

    expect(
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 2,
          maxLoopFrames: 48000,
        ),
      ),
      EngineResult.ok,
    );

    // A dry take has no heard image until one is attached from its clean
    // signal, both sides.
    expect(engine.record(), EngineResult.ok);
    engine.pump(frames: 256, input: 0.5);
    expect(engine.record(), EngineResult.ok); // finalize -> PLAYING
    engine.pump(frames: 0);
    expect(engine.snapshot().tracks.first.lanes.first.heard, isFalse);
    expect(engine.exportTrackLaneHeard(0, 0), isEmpty);
    expect(engine.exportLayerHeard(0, 0, 0), isEmpty);

    expect(engine.heardAttach(channel: 0, lane: 0), EngineResult.ok);
    engine.pump(frames: 0);
    var lane = engine.snapshot().tracks.first.lanes.first;
    expect(lane.heard, isTrue);
    expect(lane.source, LaneSource.heard);
    final attached = engine.exportTrackLaneHeard(0, 0);
    expect(attached, hasLength(512));
    expect(attached, everyElement(closeTo(0.5, 1e-6)));
    expect(engine.exportLayerHeard(0, 0, 0), attached);

    expect(
      engine.setLaneSource(channel: 0, lane: 0, source: LaneSource.clean),
      EngineResult.ok,
    );
    expect(engine.snapshot().tracks.first.lanes.first.source, LaneSource.clean);

    // Rebuild the take with a heard image of its own beside the clean one.
    final clean = engine.exportLayer(0, 0, 0);
    final heard = Float32List(2 * clean.length);
    for (var f = 0; f < clean.length; f++) {
      heard[2 * f] = 0.25;
      heard[2 * f + 1] = -0.25;
    }
    final history = engine.exportHistory(0);
    expect(engine.clear(), EngineResult.ok);
    engine.pump(frames: 0);
    expect(importLayer(engine, 0, clean), EngineResult.ok);
    // A heard image must be exactly the clean image's length.
    expect(
      engine.beginLayer(0, 0, 0, frames: clean.length - 1, heard: true),
      EngineResult.invalid,
    );
    expect(importLayer(engine, 0, heard, heard: true), EngineResult.ok);
    expect(
      engine.finalizeHistory(0, history, imageLengths: [clean.length]),
      EngineResult.ok,
    );
    expect(engine.commitSession(256, loopBeats: 0), EngineResult.ok);
    engine.pump(frames: 0);

    lane = engine.snapshot().tracks.first.lanes.first;
    expect(lane.heard, isTrue);
    expect(engine.exportLayerHeard(0, 0, 0), heard);
    expect(engine.exportTrackLaneHeard(0, 0), heard);
  });

  test('a recording at another rate goes in and comes back unconverted, and '
      'plays at the rate of the device (SEG-288)', () async {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine.start(const EngineConfig(maxLoopFrames: 48000));
    const at = RecordedRate(44100, length: 4800);
    final clean = Float32List.fromList([
      for (var i = 0; i < 4410; i++) math.sin(i / 20),
    ]);
    final heard = Float32List.fromList([
      for (final sample in clean) ...[sample / 2, -sample],
    ]);
    for (final pcm in [clean, heard]) {
      final isHeard = pcm == heard;
      expect(
        engine.beginLayer(
          0,
          0,
          0,
          frames: clean.length,
          recordedAt: at,
          heard: isHeard,
        ),
        EngineResult.ok,
      );
      expect(engine.writeLayer(0, 0, 0, pcm, heard: isHeard), EngineResult.ok);
    }
    final bytes = engine.importBytes(clean.length, recordedAt: at);
    expect(bytes, greaterThanOrEqualTo(clean.length * 4));
    expect(bytes, lessThan(4800 * 4));
    expect(
      engine.importBytes(clean.length, recordedAt: at, heard: true),
      2 * bytes,
    );
    expect(engine.importBytes(4800), greaterThanOrEqualTo(4800 * 4));
    expect(
      engine.finalizeHistory(0, TrackHistory.none, imageLengths: [at.length]),
      EngineResult.ok,
    );
    expect(engine.commitSession(at.length, loopBeats: 0), EngineResult.ok);
    engine.pump(frames: 0);

    final played = engine.exportLayer(0, 0, 0);
    expect(played, hasLength(at.length));
    expect(played[2400], closeTo(math.sin(2205 / 20), 1e-3));

    final hold = engine.holdImage(0, 0);
    expect(engine.heldRecording(hold), (frames: clean.length, hz: at.hz));
    for (final pcm in [clean, heard]) {
      final image = HeldImage(
        engine,
        hold,
        lane: 0,
        heard: pcm == heard,
        recorded: true,
      );
      expect(image.frames, clean.length);
      const io = NativeStorageIo();
      expect(await image.read(io), io.digestBytes(Uint8List.sublistView(pcm)));
    }
    expect(HeldImage(engine, hold, lane: 0).frames, at.length);
    engine.releaseHold(hold);
    expect(() => engine.heldRecording(hold), throwsStateError);
  });

  test(
    'performance-recording capture arms via the real FFI and advances frames',
    () async {
      final engine = PumpedNativeEngine();
      addTearDown(engine.dispose);
      engine.start(
        const EngineConfig(
          sampleRate: 48000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 48000,
        ),
      );

      expect(engine.snapshot().isPerfArmed, isFalse);
      // What the next arm would capture: the mono master (one enabled
      // output) and input 0 raw (#1805), no monitored input.
      expect(engine.snapshot().perfCaptureStreams, 2);
      expect(engine.snapshot().perfCaptureFrameBytes, 8);

      // A real capture dir: arm now spawns a real drain thread that writes
      // real files there (part 2), so this must be a scratch temp dir, never
      // a relative path that would litter the working directory.
      final captureDir = Directory.systemTemp.createTempSync(
        'segno_perf_ffi_test_',
      );
      addTearDown(() => captureDir.deleteSync(recursive: true));

      // Every field of the target crosses FFI: the take id lands in the
      // part's sgno chunk, the generation and ring seconds in the sidecar.
      final takeId = Uint8List.fromList(List.generate(16, (i) => i));
      expect(
        engine.perfArm(
          PerfTarget(
            captureDir: captureDir.path,
            takeId: takeId,
            liveSidecarDir: '${captureDir.path}/live',
            volumeGeneration: 7,
            partBytes: 84 + 4 * 100, // mono master: 100 frames a part
            ringSeconds: 3,
            mirrorDir: '${captureDir.path}/mirror',
            checkpointMs: 0, // only the final checkpoint
          ),
        ),
        EngineResult.ok,
      );
      engine.pump(frames: 0); // drain the arm command
      var s = engine.snapshot();
      expect(s.isPerfArmed, isTrue);
      expect(s.perfFrames, 0);

      engine.pump(frames: 256);
      s = engine.snapshot();
      // Struct-layout smoke test: perfFrames/perfOverruns actually read the
      // fields the C header declares them at, not a neighbor's bits.
      expect(s.perfFrames, 256);
      expect(s.perfOverruns, 0); // well within the ~2 s capture window

      expect(engine.perfDisarm(), EngineResult.ok);
      await saved(engine);
      engine.pump(frames: 0); // drain the disarm command (no device: no wait)
      s = engine.snapshot();
      expect(s.isPerfArmed, isFalse);
      // The trailing take-accounting fields (#1198) read where the header
      // puts them: a disarmed take with no reserve and silent input.
      expect(s.perfStopReason, PerfStopReason.disarm);
      expect(s.perfOvers, 0);

      final sidecar = File('${captureDir.path}/live/performance.json')
          .readAsStringSync();
      expect(
        sidecar,
        contains('"take_id": "000102030405060708090a0b0c0d0e0f"'),
      );
      expect(sidecar, contains('"volume_generation": 7,'));
      expect(sidecar, contains('"ring_seconds": 3,'));
      // The final checkpoint lands in the take and, byte for byte, in the
      // mirror (#1198 D4).
      final slot = File('${captureDir.path}/checkpoint-a.json');
      expect(slot.readAsStringSync(), contains('"frames": 256,'));
      expect(
        File('${captureDir.path}/mirror/checkpoint-a.json').readAsBytesSync(),
        slot.readAsBytesSync(),
      );
      expect(engine.snapshot().perfFailedCheckpoints, 0);
      expect(engine.snapshot().perfRingSeconds, 3);
      expect(File('${captureDir.path}/performance.json').existsSync(), isFalse);
      // 256 frames in parts of at most 100 frames: 100, 100, 56.
      final header = File('${captureDir.path}/master-003.wav')
          .readAsBytesSync()
          .sublist(0, 84);
      expect(header.sublist(44, 60), takeId);
      expect(header[62], 3); // part index
      expect(File('${captureDir.path}/master-004.wav').existsSync(), isFalse);
    },
  );

  test('a reserve larger than the volume stops the take at once, as '
      'reserve_reached (#1198)', () async {
    final engine = PumpedNativeEngine();
    addTearDown(engine.dispose);
    engine.start(
      const EngineConfig(
        sampleRate: 48000,
        inputChannels: 1,
        outputChannels: 1,
        maxLoopFrames: 48000,
      ),
    );
    final captureDir = Directory.systemTemp.createTempSync(
      'segno_perf_reserve_test_',
    );
    addTearDown(() => captureDir.deleteSync(recursive: true));

    expect(
      engine.perfArm(
        PerfTarget(
          captureDir: captureDir.path,
          takeId: Uint8List(16),
          reserveBytes: 1 << 62, // more than any volume holds
        ),
      ),
      EngineResult.ok,
    );
    engine
      ..pump(frames: 0)
      ..pump(frames: 256);
    expect(engine.perfDisarm(), EngineResult.ok);
    await saved(engine);

    expect(engine.snapshot().perfStopReason, PerfStopReason.reserveReached);
    expect(
      File('${captureDir.path}/performance.json').readAsStringSync(),
      contains('"stopped_early": "reserve_reached"'),
    );
    expect(File('${captureDir.path}/master-001.wav').lengthSync(), 84);
  });

  group('TempoControl (real FFI)', () {
    late PumpedNativeEngine engine;

    setUp(() {
      engine = PumpedNativeEngine()
        ..start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 48000,
          ),
        );
    });
    tearDown(() => engine.dispose());

    test('the presented snapshot carries the facts it does not override', () {
      // The pump presents a configured-but-undriven engine as running. It
      // used to rebuild the snapshot from a hand-written field list, which
      // silently dropped every field added after that list was written;
      // these are facts from the real one, off their defaults, that the
      // rebuild would have lost.
      engine
        ..pump(frames: 0)
        ..setOutputLevel(bus: 0, level: 0.5)
        ..setOutputMute(bus: 0, muted: true)
        ..cutSound()
        ..pump(frames: 64);
      final s = engine.snapshot();
      expect(s.isRunning, isTrue, reason: 'the override still applies');
      expect(s.outputBusCount, greaterThan(0));
      expect(s.outputLevels[0], 0.5);
      expect(s.outputMuted[0], isTrue);
      expect(s.tailResetRev, greaterThan(0));
      expect(s.perfCaptureBus, isNot(-1));
      expect(s.inputPeaks, hasLength(s.inputChannels));
    });

    test('a fresh engine reads the grid-off defaults', () {
      engine.pump(frames: 0);
      final s = engine.snapshot();
      expect(s.tempoBpm, 0);
      expect(s.tempoSource, TempoSource.none);
      expect(s.tsNum, 4);
      expect(s.tsDen, 4);
      expect(s.syncTempo, isTrue);
      expect(s.quantizeDiv, GridDivision.off);
      expect(s.clickMode, ClickMode.off);
      expect(s.clickMask, 0);
      expect(s.clickVolume, 1);
      expect(s.countInBars, 0);
      expect(s.countingIn, isFalse);
      expect(s.countInBeatsLeft, 0);
    });

    test('setTempo sets the bpm and manual source, clamped to 30..300', () {
      expect(engine.setTempo(140), EngineResult.ok);
      engine.pump(frames: 0);
      var s = engine.snapshot();
      expect(s.tempoBpm, closeTo(140, 1e-3));
      expect(s.tempoSource, TempoSource.manual);

      engine
        ..setTempo(1000)
        ..pump(frames: 0);
      s = engine.snapshot();
      expect(s.tempoBpm, closeTo(300, 1e-3));

      engine
        ..setTempo(1)
        ..pump(frames: 0);
      s = engine.snapshot();
      expect(s.tempoBpm, closeTo(30, 1e-3));
    });

    test('setTimeSignature accepts every valid signature and rejects an '
        'invalid one', () {
      expect(engine.setTimeSignature(7, 4), EngineResult.ok);
      engine.pump(frames: 0);
      var s = engine.snapshot();
      expect(s.tsNum, 7);
      expect(s.tsDen, 4);

      expect(engine.setTimeSignature(15, 8), EngineResult.ok);
      engine.pump(frames: 0);
      s = engine.snapshot();
      expect(s.tsNum, 15);
      expect(s.tsDen, 8);

      // 2/8 and 8/4 are outside the 17 Sheeran-verified signatures — the
      // exported wrapper rejects them before ever posting to the ring.
      expect(engine.setTimeSignature(2, 8), EngineResult.invalid);
      expect(engine.setTimeSignature(8, 4), EngineResult.invalid);
      engine.pump(frames: 0);
      // Rejected calls leave the published signature untouched.
      expect(engine.snapshot().tsNum, 15);
      expect(engine.snapshot().tsDen, 8);
    });

    test('tapTempo requires two taps in range to set the tempo', () {
      // A lone first tap sets nothing.
      expect(engine.tapTempo(), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tempoSource, TempoSource.none);

      // A second tap ~500 ms later (block-granular via frame_clock, which the
      // pump advances) lands at 120 BPM, inside 30..300.
      engine.pump(frames: 24000); // 500 ms @ 48 kHz
      expect(engine.tapTempo(), EngineResult.ok);
      engine.pump(frames: 0);
      final s = engine.snapshot();
      expect(s.tempoSource, TempoSource.tapped);
      expect(s.tempoBpm, closeTo(120, 1));
    });

    test('setSyncTempo toggles the published flag', () {
      expect(engine.snapshot().syncTempo, isTrue);
      expect(engine.setSyncTempo(on: false), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().syncTempo, isFalse);
      expect(engine.setSyncTempo(on: true), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().syncTempo, isTrue);
    });

    test('record timing publishes each remembered granularity', () {
      for (final div in GridDivision.values) {
        expect(
          engine.setRecordTimingSettings(
            defaultTiming: RecordTiming.immediately,
            rememberedDivision: div,
            trackOverrides: const {},
            editMask: 1,
          ),
          EngineResult.ok,
        );
        engine.pump(frames: 0);
        expect(engine.snapshot().quantizeDiv, div);
      }
    });

    test('setClickMode publishes the mode for every value', () {
      for (final mode in ClickMode.values) {
        expect(engine.setClickMode(mode), EngineResult.ok);
        engine.pump(frames: 0);
        expect(engine.snapshot().clickMode, mode);
      }
    });

    test('setClickOutput publishes the output mask', () {
      expect(engine.setClickOutput(0x1), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().clickMask, 0x1);
    });

    test('setClickVolume clamps to 0..LE_MAX_GAIN', () {
      expect(engine.setClickVolume(1.5), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().clickVolume, closeTo(1.5, 1e-3));

      engine
        ..setClickVolume(-1)
        ..pump(frames: 0);
      expect(engine.snapshot().clickVolume, 0);

      engine
        ..setClickVolume(10)
        ..pump(frames: 0);
      expect(engine.snapshot().clickVolume, closeTo(LE_MAX_GAIN, 1e-3));
    });

    test('record-start pair publishes bars and rejects unsupported values', () {
      expect(
        engine.setRecordStartSettings(
          countInBars: 2,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        ),
        EngineResult.ok,
      );
      engine.pump(frames: 0);
      expect(engine.snapshot().countInBars, 2);

      expect(
        engine.setRecordStartSettings(
          countInBars: -1,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        ),
        EngineResult.invalid,
      );
      expect(
        engine.setRecordStartSettings(
          countInBars: LE_COUNT_IN_MAX_BARS + 1,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        ),
        EngineResult.invalid,
      );
      engine.pump(frames: 0);
      // Rejected calls leave the published count-in length untouched.
      expect(engine.snapshot().countInBars, 2);

      expect(
        engine.setRecordStartSettings(
          countInBars: 0,
          soundStart: false,
          editKind: RecordStartEditKind.countIn,
        ),
        EngineResult.ok,
      );
      engine.pump(frames: 0);
      expect(engine.snapshot().countInBars, 0);
    });

    test(
      'setTrackLengthPreset publishes AUTO, rejects bad args and capacity',
      () {
        expect(
          engine.setTrackLengthPreset(channel: 0, bars: 0), // AUTO
          EngineResult.ok,
        );
        engine.pump(frames: 0);
        expect(engine.snapshot().tracks.first.lengthPresetBars, 0);

        expect(
          engine.setTrackLengthPreset(channel: 0, bars: -1),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackLengthPreset(
            channel: 0,
            bars: LE_LENGTH_PRESET_MAX_BARS + 1,
          ),
          EngineResult.invalid,
        );

        // 1 bar at 4/4, worst-case 30 BPM, sr 48000 needs 384000 frames —
        // this engine's maxLoopFrames (48000, 1 second) cannot hold it, so
        // the D17 allocation guard rejects it through the real FFI call
        // (le_result -6 round-tripping to EngineResult.capacity).
        expect(
          engine.setTrackLengthPreset(channel: 0, bars: 1),
          EngineResult.capacity,
        );
        engine.pump(frames: 0);
        // Rejected calls leave the published preset untouched.
        expect(engine.snapshot().tracks.first.lengthPresetBars, 0);
      },
    );
  });

  group('LooperModeControl (real FFI, B2a)', () {
    late PumpedNativeEngine engine;

    setUp(() {
      engine = PumpedNativeEngine()
        ..start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 48000,
          ),
        );
    });
    tearDown(() => engine.dispose());

    test('a fresh engine reads the multi default', () {
      engine.pump(frames: 0);
      expect(engine.snapshot().looperMode, LooperMode.multi);
    });

    test('setLooperMode publishes every value while every track is empty', () {
      for (final mode in LooperMode.values) {
        expect(engine.setLooperMode(mode), EngineResult.ok);
        engine.pump(frames: 0);
        expect(engine.snapshot().looperMode, mode);
      }
    });

    test('setLooperMode over a playing take stops it and switches', () {
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 256, input: 0.5);
      expect(engine.record(), EngineResult.ok); // finalize -> PLAYING
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks.first.state, TrackState.playing);

      // The accepted rule: playing loops are stopped ahead of the switch,
      // the take stays, the mode applies.
      expect(engine.looperModeGate(LooperMode.sync), LooperModeGate.playing);
      expect(engine.setLooperMode(LooperMode.sync), EngineResult.ok);
      engine.pump(frames: 0);
      final after = engine.snapshot();
      expect(after.looperMode, LooperMode.sync);
      expect(after.tracks.first.state, TrackState.stopped);
      expect(after.tracks.first.lengthFrames, greaterThan(0));
    });

    test('a timing track of half the loop becomes the loop', () {
      expect(engine.setLooperMode(LooperMode.sync), EngineResult.ok);
      expect(engine.setSyncTempo(on: false), EngineResult.ok);
      engine.pump(frames: 0);
      for (final (channel, frames) in [(0, 256), (1, 128)]) {
        expect(engine.record(channel: channel), EngineResult.ok);
        if (channel == 1) engine.pump(frames: 256); // to the loop top
        engine.pump(frames: frames, input: 0.5);
        expect(engine.record(channel: channel), EngineResult.ok);
        engine.pump(frames: 0);
      }
      var snapshot = engine.snapshot();
      expect(snapshot.primaryTrack, 0);
      expect(snapshot.masterLengthFrames, 256);
      expect(engine.timingTrackGate(channel: 0), LooperModeGate.open);
      expect(engine.timingTrackGate(channel: 1), LooperModeGate.playing);

      expect(engine.crownPrimary(channel: 1), EngineResult.ok);
      engine.pump(frames: 0);
      snapshot = engine.snapshot();
      expect(snapshot.primaryTrack, 1);
      expect(snapshot.masterLengthFrames, 128);
      expect(
        [for (final track in snapshot.tracks.take(2)) track.lengthFrames],
        [256, 128],
      );
      expect([
        for (final track in snapshot.tracks.take(2)) track.state,
      ], everyElement(TrackState.stopped));
    });

    test('setRhythmTracks reaches the snapshot, track 1 by default '
        '(SEG-203)', () {
      expect(engine.snapshot().rhythmMask, 1);
      expect(engine.setRhythmTracks(mask: 0x5), EngineResult.ok);
      expect(engine.snapshot().rhythmMask, 0x5);
    });

    test('looperModeUnfit names the take a mode cannot start with', () {
      expect(engine.looperModeUnfit(LooperMode.multi), isEmpty);
      // Free takes any lengths: 256 frames on track 1, 384 on track 2.
      expect(engine.setLooperMode(LooperMode.free), EngineResult.ok);
      engine.pump(frames: 0);
      for (final (channel, frames) in [(0, 256), (1, 384)]) {
        expect(engine.record(channel: channel), EngineResult.ok);
        engine.pump(frames: frames, input: 0.5);
        expect(engine.record(channel: channel), EngineResult.ok);
        engine.pump(frames: 0);
      }
      final lengths = [
        for (final track in engine.snapshot().tracks.take(2))
          track.lengthFrames,
      ];
      expect(lengths, [256, 384]);

      // 384 is not a whole multiple of 256, so Multi and Sync refuse. Either
      // track could go; the lower one is kept.
      expect(engine.looperModeGate(LooperMode.multi), LooperModeGate.spans);
      expect(engine.looperModeUnfit(LooperMode.multi), [1]);
      expect(engine.looperModeUnfit(LooperMode.sync), [1]);
      expect(engine.looperModeUnfit(LooperMode.song), isEmpty);
      expect(engine.looperModeUnfit(LooperMode.free), isEmpty);
    });

    test('setLooperMode is refused while a take records', () {
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 256, input: 0.5);
      expect(engine.looperModeGate(LooperMode.free), LooperModeGate.capturing);
      expect(engine.setLooperMode(LooperMode.free), EngineResult.invalid);
      engine.pump(frames: 0);
      expect(engine.snapshot().looperMode, LooperMode.multi);
      expect(engine.snapshot().tracks.first.state, TrackState.recording);
    });
  });

  group('Rec-mode Stop park (real FFI, #1782)', () {
    late PumpedNativeEngine engine;

    setUp(() {
      engine = PumpedNativeEngine()
        ..start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 48000,
          ),
        );
      // A 4800-frame loop, then Record timing at the loop top.
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 4800, input: 0.5);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 960);
      expect(
        engine.setRecordTimingSettings(
          defaultTiming: RecordTiming.loopStart,
          rememberedDivision: GridDivision.off,
          trackOverrides: const {},
          editMask: 1,
        ),
        EngineResult.ok,
      );
      engine.pump(frames: 0);
    });
    tearDown(() => engine.dispose());

    int toTop() {
      final s = engine.snapshot();
      return s.masterLengthFrames - s.masterPositionFrames;
    }

    test('an overdub with a quantized end runs to the loop top and parks '
        'there, muted', () {
      expect(engine.record(), EngineResult.ok); // the punch-in, at the top
      engine.pump(frames: toTop(), input: 0.25);
      expect(engine.snapshot().tracks.first.state, TrackState.overdubbing);
      engine.pump(frames: 1200, input: 0.25);
      expect(engine.stopRecordPark(channel: 0, following: 1), EngineResult.ok);
      expect(engine.setLaneMute(muted: true), EngineResult.ok);
      engine.pump(frames: toTop() - 1, input: 0.25);
      var track = engine.snapshot().tracks.first;
      expect(track.state, TrackState.overdubbing);
      expect(track.pending, isTrue);
      engine.pump(frames: 1, input: 0.25);
      track = engine.snapshot().tracks.first;
      expect(track.state, TrackState.stopped);
      expect(track.muted, isTrue);
      expect(track.pending, isFalse);
    });

    test('refuses a negative following count', () {
      expect(
        engine.stopRecordPark(channel: 0, following: -1),
        EngineResult.invalid,
      );
    });
  });

  group('history mode gate (real FFI)', () {
    late PumpedNativeEngine engine;

    setUp(() {
      engine = PumpedNativeEngine();
      expect(
        engine.start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 48000,
          ),
        ),
        EngineResult.ok,
      );
    });
    tearDown(() => engine.dispose());

    void recordFreeTracks() {
      expect(engine.setLooperMode(LooperMode.free), EngineResult.ok);
      expect(
        engine.setRecordTimingSettings(
          defaultTiming: RecordTiming.immediately,
          rememberedDivision: GridDivision.off,
          trackOverrides: const {},
          editMask: 1,
        ),
        EngineResult.ok,
      );
      engine.pump(frames: 0);
      for (final (channel, frames) in [(0, 500), (1, 750)]) {
        expect(engine.record(channel: channel), EngineResult.ok);
        engine.pump(frames: frames, input: 0.25 * (channel + 1));
        expect(engine.record(channel: channel), EngineResult.ok);
        // Let Free mode's first-take seam finalization complete before edits.
        engine.pump(frames: 480, input: 0.25 * (channel + 1));
        expect(
          engine.spareTail(channel: channel, following: 1),
          EngineResult.ok,
        );
        expect(engine.stopTrack(channel: channel), EngineResult.ok);
        engine.pump(frames: 0);
        expect(engine.snapshot().tracks[channel].lengthFrames, frames);
      }
    }

    test('preflights the full redo mask without consuming hidden history', () {
      recordFreeTracks();
      for (final channel in [0, 1]) {
        expect(engine.undo(channel: channel), EngineResult.ok);
        engine.pump(frames: 0);
      }
      expect(engine.setLooperMode(LooperMode.multi), EngineResult.ok);
      engine.pump(frames: 0);
      final before = engine.snapshot();
      expect(before.tracks[0].state, TrackState.empty);
      expect(before.tracks[1].state, TrackState.empty);
      expect(before.tracks[0].redoDepth, 1);
      expect(before.tracks[1].redoDepth, 1);

      // Each take alone can define a grid. Together, 500 and 750 frames
      // cannot both use Multi's integer multiples of one shared master.
      for (final mask in [1, 2]) {
        expect(
          engine.historyModeGate(channels: mask, redo: true),
          EngineResult.ok,
        );
      }
      for (var query = 0; query < 2; query++) {
        expect(
          engine.historyModeGate(channels: 3, redo: true),
          EngineResult.modeMismatch,
        );
      }
      expect(engine.historyModeGate(channels: 3, redo: false), EngineResult.ok);
      engine.pump(frames: 0);
      final after = engine.snapshot();
      expect(after.tracks[0], before.tracks[0]);
      expect(after.tracks[1], before.tracks[1]);
      expect(after.masterLengthFrames, before.masterLengthFrames);

      expect(engine.redo(), EngineResult.ok);
      engine.pump(frames: 0);
      expect(
        engine.historyModeGate(channels: 2, redo: true),
        EngineResult.modeMismatch,
      );
      expect(engine.redo(channel: 1), EngineResult.modeMismatch);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[1], before.tracks[1]);

      // Refusal retained the take: after moving to Free the same redo works.
      expect(engine.setLooperMode(LooperMode.free), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.historyModeGate(channels: 2, redo: true), EngineResult.ok);
      expect(engine.redo(channel: 1), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[1].lengthFrames, 750);
      expect(engine.snapshot().tracks[1].redoDepth, 0);
      final restored = engine.exportTrack(1);
      expect(restored, hasLength(750));
      expect(restored, everyElement(closeTo(0.5, 1e-6)));
    });

    test(
      'distinguishes undo restore from redo and preserves refused audio',
      () {
        recordFreeTracks();
        expect(engine.clearUndoable(channel: 1), EngineResult.ok);
        engine.pump(frames: 0);
        expect(engine.setLooperMode(LooperMode.multi), EngineResult.ok);
        engine.pump(frames: 0);
        expect(engine.undoRestoresClear(channel: 1), isTrue);
        final before = engine.snapshot();
        expect(before.tracks[0].lengthFrames, 500);
        expect(before.tracks[1].state, TrackState.empty);
        expect(
          engine.historyModeGate(channels: 2, redo: true),
          EngineResult.ok,
        );
        expect(
          engine.historyModeGate(channels: 2, redo: false),
          EngineResult.modeMismatch,
        );
        expect(engine.undo(channel: 1), EngineResult.modeMismatch);
        engine.pump(frames: 0);
        expect(engine.snapshot().tracks[1], before.tracks[1]);
        expect(engine.undoRestoresClear(channel: 1), isTrue);

        expect(engine.setLooperMode(LooperMode.free), EngineResult.ok);
        engine.pump(frames: 0);
        expect(
          engine.historyModeGate(channels: 2, redo: false),
          EngineResult.ok,
        );
        expect(engine.undo(channel: 1), EngineResult.ok);
        engine.pump(frames: 0);
        expect(engine.snapshot().tracks[1].lengthFrames, 750);
        final restored = engine.exportTrack(1);
        expect(restored, hasLength(750));
        expect(restored, everyElement(closeTo(0.5, 1e-6)));
      },
    );

    test('reports pending mode work until the audio callback applies it', () {
      recordFreeTracks();
      expect(engine.clearUndoable(channel: 1), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.undoRestoresClear(channel: 1), isTrue);
      expect(engine.setLooperMode(LooperMode.song), EngineResult.ok);
      expect(
        engine.historyModeGate(channels: 2, redo: false),
        EngineResult.notReady,
      );
      expect(engine.snapshot().looperMode, LooperMode.free);
      engine.pump(frames: 0);
      expect(engine.snapshot().looperMode, LooperMode.song);
      expect(engine.historyModeGate(channels: 2, redo: false), EngineResult.ok);
      expect(engine.undo(channel: 1), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[1].lengthFrames, 750);
    });

    test('rejects calls after the native handle is disposed', () {
      engine.dispose();
      expect(
        () => engine.historyModeGate(channels: 1, redo: false),
        throwsA(
          isA<EngineException>().having(
            (error) => error.result,
            'result',
            EngineResult.invalid,
          ),
        ),
      );
    });
  });

  group('fx chain fingerprint (native-side properties)', () {
    late PumpedNativeEngine engine;

    setUp(() {
      engine = PumpedNativeEngine()
        ..start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 48000,
          ),
        );
    });
    tearDown(() => engine.dispose());

    void applyLaneChain(List<TrackEffectType> types) {
      for (var i = 0; i < types.length; i++) {
        engine.setLaneFx(channel: 0, lane: 0, index: i, type: types[i]);
      }
      engine
        ..setLaneFxCount(channel: 0, lane: 0, count: types.length)
        ..pump(frames: 0); // drain the fx ring commands
    }

    test('an empty lane fingerprints to the FNV offset basis', () {
      expect(
        engine.laneFxFingerprint(channel: 0, lane: 0),
        FxFingerprint.offset,
      );
    });

    test('reordering the chain changes the fingerprint (order-sensitive)', () {
      applyLaneChain([TrackEffectType.drive, TrackEffectType.reverb]);
      final fpAb = engine.laneFxFingerprint(channel: 0, lane: 0);
      applyLaneChain([TrackEffectType.reverb, TrackEffectType.drive]);
      final fpBa = engine.laneFxFingerprint(channel: 0, lane: 0);
      expect(fpAb, isNot(fpBa));
    });

    test('flipping a slot enabled flag changes the fingerprint and back', () {
      applyLaneChain([TrackEffectType.drive]);
      final enabled = engine.laneFxFingerprint(channel: 0, lane: 0);

      expect(
        engine.setLaneFxEnabled(channel: 0, lane: 0, index: 0, enabled: false),
        EngineResult.ok,
      );
      expect(engine.laneFxFingerprint(channel: 0, lane: 0), isNot(enabled));

      expect(
        engine.setLaneFxEnabled(channel: 0, lane: 0, index: 0, enabled: true),
        EngineResult.ok,
      );
      expect(engine.laneFxFingerprint(channel: 0, lane: 0), enabled);
    });

    test('flipping the chain enabled flag changes the fingerprint', () {
      applyLaneChain([TrackEffectType.drive]);
      final enabled = engine.laneFxFingerprint(channel: 0, lane: 0);

      expect(
        engine.setLaneFxChainEnabled(channel: 0, lane: 0, enabled: false),
        EngineResult.ok,
      );
      expect(engine.laneFxFingerprint(channel: 0, lane: 0), isNot(enabled));
    });

    test('an EMPTY chain keeps the offset basis even with the chain disabled '
        '(D-FPEMPTY)', () {
      expect(
        engine.setLaneFxChainEnabled(channel: 0, lane: 0, enabled: false),
        EngineResult.ok,
      );
      expect(
        engine.laneFxFingerprint(channel: 0, lane: 0),
        FxFingerprint.offset,
      );
    });

    test('monitor fingerprint reacts to its enable flags (twin)', () {
      engine
        ..setMonitorInputFx(input: 0, index: 0, type: TrackEffectType.delay)
        ..setMonitorInputFxCount(input: 0, count: 1)
        ..pump(frames: 0);
      final enabled = engine.monitorFxFingerprint(input: 0);

      expect(
        engine.setMonitorInputFxEnabled(input: 0, index: 0, enabled: false),
        EngineResult.ok,
      );
      expect(engine.monitorFxFingerprint(input: 0), isNot(enabled));

      expect(
        engine.setMonitorInputFxEnabled(input: 0, index: 0, enabled: true),
        EngineResult.ok,
      );
      expect(engine.monitorFxFingerprint(input: 0), enabled);

      expect(
        engine.setMonitorInputFxChainEnabled(input: 0, enabled: false),
        EngineResult.ok,
      );
      expect(engine.monitorFxFingerprint(input: 0), isNot(enabled));
    });

    // Track-stage + Master insert setters (FX v3 part 1b): the native engine
    // validates every argument, so an ok/invalid split across the same call
    // proves each argument passes through the FFI seam intact.
    test('track chain setters pass through with native validation', () {
      expect(
        engine.setTrackFx(channel: 0, index: 0, type: TrackEffectType.drive),
        EngineResult.ok,
      );
      expect(engine.setTrackFxCount(channel: 0, count: 1), EngineResult.ok);
      expect(
        engine.setTrackFxParam(channel: 0, index: 0, param: 1, value: 0.5),
        EngineResult.ok,
      );
      expect(
        engine.setTrackFxEnabled(channel: 0, index: 0, enabled: false),
        EngineResult.ok,
      );
      expect(
        engine.setTrackFxChainEnabled(channel: 0, enabled: false),
        EngineResult.ok,
      );

      expect(
        engine.setTrackFx(channel: -1, index: 0, type: TrackEffectType.drive),
        EngineResult.invalid,
      );
      expect(
        engine.setTrackFx(channel: 0, index: 99, type: TrackEffectType.drive),
        EngineResult.invalid,
      );
      expect(
        engine.setTrackFxParam(channel: 0, index: 0, param: 99, value: 0.5),
        EngineResult.invalid,
      );
      expect(
        engine.setTrackFxEnabled(channel: 99, index: 0, enabled: true),
        EngineResult.invalid,
      );
      expect(
        engine.setTrackFxChainEnabled(channel: -1, enabled: true),
        EngineResult.invalid,
      );
    });

    test("a track's effects on the live input, the armed track, an input "
        "that sounds only while recording and Stop's mute pass through with "
        'native validation (SEG-125)', () {
      for (final mode in MonitorThrough.values) {
        expect(
          engine.setTrackMonitorThrough(channel: 0, mode: mode),
          EngineResult.ok,
        );
      }
      expect(
        engine.setTrackMonitorThrough(channel: -1, mode: MonitorThrough.off),
        EngineResult.invalid,
      );
      expect(engine.setArmedTrack(0), EngineResult.ok);
      expect(engine.setArmedTrack(null), EngineResult.ok);
      expect(engine.setArmedTrack(99), EngineResult.invalid);
      expect(
        engine.setMonitorWhileRecording(input: 0, enabled: true),
        EngineResult.ok,
      );
      expect(
        engine.setMonitorWhileRecording(input: -1, enabled: true),
        EngineResult.invalid,
      );
      expect(engine.setLaneMute(muted: true, byStop: true), EngineResult.ok);
      expect(engine.setLaneMute(muted: false), EngineResult.ok);
    });

    test('master chain setters pass through with native validation', () {
      expect(
        engine.setOutputFx(bus: 0, index: 0, type: TrackEffectType.reverb),
        EngineResult.ok,
      );
      expect(engine.setOutputFxCount(bus: 0, count: 1), EngineResult.ok);
      expect(
        engine.setOutputFxParam(bus: 0, index: 0, param: 0, value: 0.5),
        EngineResult.ok,
      );
      expect(
        engine.setOutputFxEnabled(bus: 0, index: 0, enabled: false),
        EngineResult.ok,
      );
      expect(
        engine.setOutputFxChainEnabled(bus: 0, enabled: false),
        EngineResult.ok,
      );

      expect(
        engine.setOutputFx(bus: 0, index: -1, type: TrackEffectType.reverb),
        EngineResult.invalid,
      );
      expect(
        engine.setOutputFxParam(bus: 0, index: 99, param: 0, value: 0.5),
        EngineResult.invalid,
      );
      expect(
        engine.setOutputFxEnabled(bus: 0, index: 99, enabled: true),
        EngineResult.invalid,
      );
    });
  });

  group('lane wet-cache telemetry (real FFI)', () {
    late PumpedNativeEngine engine;

    setUp(() {
      engine = PumpedNativeEngine()
        ..start(
          const EngineConfig(
            sampleRate: 48000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 48000,
          ),
        );
    });
    tearDown(() => engine.dispose());

    test('reports every lane of every track in one sweep', () {
      // The map's coverage is the batch contract: (channel, lane) for every
      // active track times every lane slot, from ONE native call (#418) —
      // never a per-lane drain loop.
      final states = engine.laneCacheStates();
      expect(states, isNotEmpty);
      expect(states.length % LE_MAX_LANES, 0);
      // Nothing recorded and no chain, so there is no key to render — the
      // honest report is live everywhere, which is also what the cache's own
      // "when in doubt, play live" contract requires.
      expect(states.values.toSet(), {LaneCacheState.live});
      for (var i = 0; i < states.length; i++) {
        expect(states, contains((i ~/ LE_MAX_LANES, i % LE_MAX_LANES)));
      }
    });

    test('a track with nothing to transpose has no Transpose render given up '
        'on, nor does a channel past the rig', () {
      expect(engine.transposeCacheState(channel: 0), LaneCacheState.live);
      expect(engine.transposeCacheState(channel: 99), LaneCacheState.live);
    });

    test('polling it repeatedly is safe and stable', () {
      // Each call drains events and runs one scheduler pass; the repository
      // polls it every tick while the gate is open, so it has to survive
      // being hammered.
      for (var i = 0; i < 50; i++) {
        engine.pump(frames: 128);
        expect(engine.laneCacheStates(), isNotEmpty);
      }
    });
  });

  group('reopen through the real FFI', () {
    const config = EngineConfig(
      sampleRate: 48000,
      inputChannels: 1,
      outputChannels: 1,
      maxLoopFrames: 1000,
    );

    test('keeps the recorded loop stopped at the head and resumes on play', () {
      final engine = PumpedNativeEngine()..start(config);
      addTearDown(engine.dispose);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 64, input: .5);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[0].state, TrackState.playing);
      expect(engine.snapshot().tracks[0].lengthFrames, 64);
      final before = engine.exportTrack(0);

      engine.simulateDeviceLoss();
      expect(engine.snapshot().devicePresent, isFalse);
      expect(engine.snapshot().isRunning, isTrue);
      expect(engine.stop(), EngineResult.ok);

      final reopened = engine.reopen(config);
      expect(reopened.result, EngineResult.ok);
      expect(reopened.outcome, ReopenOutcome.retained);
      expect(reopened.droppedTracks, 0);
      final s = engine.snapshot();
      expect(s.devicePresent, isTrue);
      expect(s.tracks[0].state, TrackState.stopped);
      expect(s.tracks[0].lengthFrames, 64);
      expect(s.masterPositionFrames, 0);
      expect(engine.exportTrack(0), before);
      engine.pump(frames: 64);
      expect(engine.snapshot().masterPositionFrames, 0);
      expect(engine.play(), EngineResult.ok);
      engine.pump(frames: 32);
      expect(engine.snapshot().tracks[0].state, TrackState.playing);
      expect(engine.snapshot().outputPeaks[0], closeTo(.5, 1e-6));
    });

    test('a rate change clears and says so', () {
      final engine = PumpedNativeEngine()..start(config);
      addTearDown(engine.dispose);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 64, input: .5);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 0);
      final reopened = engine.reopen(
        const EngineConfig(
          sampleRate: 44100,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 1000,
        ),
      );
      expect(reopened.result, EngineResult.ok);
      expect(reopened.outcome, ReopenOutcome.clearedRate);
      expect(engine.snapshot().sampleRate, 44100);
      expect(engine.snapshot().tracks[0].state, TrackState.empty);
    });

    test('an undo pressed while the device was away drops only its track', () {
      final engine = PumpedNativeEngine()..start(config);
      addTearDown(engine.dispose);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 64, input: .5);
      expect(engine.record(), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.record(channel: 1), EngineResult.ok);
      engine.pump(frames: 64, input: .25);
      expect(engine.record(channel: 1), EngineResult.ok);
      engine.pump(frames: 0);
      expect(engine.snapshot().tracks[1].state, TrackState.playing);
      final before = engine.exportTrack(0);
      engine.simulateDeviceLoss();
      expect(engine.stop(), EngineResult.ok);
      // No callbacks run: the press sits in the ring, never applied.
      expect(engine.undo(channel: 1), EngineResult.ok);
      final reopened = engine.reopen(config);
      expect(reopened.result, EngineResult.ok);
      expect(reopened.outcome, ReopenOutcome.retainedPartial);
      expect(reopened.droppedTracks, 1 << 1);
      final s = engine.snapshot();
      expect(s.tracks[0].state, TrackState.stopped);
      expect(s.tracks[0].lengthFrames, 64);
      expect(engine.exportTrack(0), before);
      expect(s.tracks[1].state, TrackState.empty);
      expect(s.tracks[1].lengthFrames, 0);
    });
  });
}
