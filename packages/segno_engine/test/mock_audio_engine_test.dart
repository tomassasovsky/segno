import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

void main() {
  group('MockAudioEngine', () {
    test('the tuner mute follows the native rules', () {
      final engine = MockAudioEngine(inputChannels: 4);
      // Disarmed: refused, stored as 0.
      expect(engine.setTunerMute(inputMask: 0x1), EngineResult.ok);
      expect(engine.snapshot().tunerMuteMask, 0);

      engine.setTunerInput(input: 2);
      expect(engine.setTunerMute(inputMask: 0xC), EngineResult.ok);
      expect(engine.snapshot().tunerMuteMask, 0xC);
      // Absent inputs are dropped.
      engine.setTunerMute(inputMask: 0xFF);
      expect(engine.snapshot().tunerMuteMask, 0xF);

      // Every arm, move or disarm clears it.
      engine.setTunerInput(input: 3);
      expect(engine.snapshot().tunerMuteMask, 0);
      engine
        ..setTunerMute(inputMask: 0x8)
        ..setTunerInput(input: -1);
      expect(engine.snapshot().tunerMuteMask, 0);
    });

    late MockAudioEngine engine;

    setUp(() => engine = MockAudioEngine());

    test('history gate stays open because the mock keeps no edit history', () {
      for (final redo in [false, true]) {
        expect(
          engine.historyModeGate(channels: 3, redo: redo),
          EngineResult.ok,
        );
      }
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      final before = engine.snapshot();
      expect(engine.historyModeGate(channels: 3, redo: true), EngineResult.ok);
      expect(engine.snapshot().tracks, before.tracks);
    });

    test('spareTail needs a running engine (#1773)', () {
      expect(engine.spareTail(), EngineResult.notRunning);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(engine.spareTail(channel: 2, following: 3), EngineResult.ok);
    });

    test('stopRecordPark needs a running engine (#1782)', () {
      expect(engine.stopRecordPark(channel: 0), EngineResult.notRunning);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(engine.stopRecordPark(channel: 2, following: 3), EngineResult.ok);
    });

    test(
      'speed needs material the mock never holds, so capture stays open',
      () {
        expect(
          engine.setSpeed(SpeedFactor.half).result,
          EngineResult.notRunning,
        );
        expect(engine.start(engine.defaultConfig), EngineResult.ok);
        final admitted = engine.setSpeed(SpeedFactor.half);
        expect(admitted.result, EngineResult.invalid);
        expect(admitted.request, 0);
        expect(engine.snapshot().speed, SpeedFactor.normal);
        expect(engine.record(), EngineResult.ok);
      },
    );

    test('transpose needs material the mock lacks; its bypass is a global '
        'request with a receipt', () {
      expect(
        engine.transposeStep(channel: 0, delta: 1).result,
        EngineResult.notRunning,
      );
      expect(
        engine.setTransposeBypass(bypassed: true).result,
        EngineResult.notRunning,
      );
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(
        engine.transposeStep(channel: 0, delta: 1).result,
        EngineResult.invalid,
      );
      expect(
        engine.installTranspose(channel: 0, semitones: 3).result,
        EngineResult.invalid,
      );
      final bypass = engine.setTransposeBypass(bypassed: true);
      expect(bypass.result, EngineResult.ok);
      expect(bypass.request, isNonZero);
      expect(engine.readRequestResult(bypass.request), EngineResult.ok);
      expect(engine.readRequestResult(bypass.request), EngineResult.invalid);
      expect(engine.snapshot().transposeBypass, isTrue);
      expect(engine.record(), EngineResult.ok); // nothing is transposed
      engine.setTransposeBypass(bypassed: false);
      expect(engine.snapshot().transposeBypass, isFalse);
      engine.setTransposeBypass(bypassed: true);
      expect(engine.stop(), EngineResult.ok);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      // Configure resets it with the material.
      expect(engine.snapshot().transposeBypass, isFalse);
    });

    test('Quantize is a setting with a receipt that configure resets '
        '(SEG-306)', () {
      const eighths = LoopQuantize(LoopQuantizeNote.eighth, amount: 80);
      expect(
        engine.setLoopQuantize(value: eighths).result,
        EngineResult.notRunning,
      );
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(engine.setLoopQuantize().result, EngineResult.invalid);
      expect(
        engine
            .setLoopQuantize(
              value: const LoopQuantize(LoopQuantizeNote.eighth, amount: 101),
            )
            .result,
        EngineResult.invalid,
      );
      final request = engine.setLoopQuantize(value: eighths).request;
      expect(engine.readRequestResult(request), EngineResult.ok);
      engine
        ..setLoopQuantize(channel: 2, value: LoopQuantize.off)
        ..setLoopQuantizeBypass(bypassed: true);
      var s = engine.snapshot();
      expect(s.loopQuantize, eighths);
      expect(s.loopQuantizeBypass, isTrue);
      expect(s.tracks[2].loopQuantizeOverride, LoopQuantize.off);
      expect(s.tracks[0].loopQuantizeOverride, isNull);
      expect(s.tracks[0].loopQuantizeState, LoopQuantizeState.asPlayed);
      engine.setLoopQuantize(channel: 2);
      expect(engine.snapshot().tracks[2].loopQuantizeOverride, isNull);
      expect(engine.stop(), EngineResult.ok);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      s = engine.snapshot();
      expect(s.loopQuantize, LoopQuantize.off);
      expect(s.loopQuantizeBypass, isFalse);
    });

    test('follow tempo and pitch are settings with receipts that configure '
        'resets', () {
      expect(
        engine.setFollowTempo(follow: true).result,
        EngineResult.notRunning,
      );
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(engine.setFollowTempo().result, EngineResult.invalid);
      expect(engine.setPitchMode().result, EngineResult.invalid);
      expect(
        engine.setFollowTempo(channel: 99, follow: true).result,
        EngineResult.invalid,
      );
      final follow = engine.setFollowTempo(follow: true);
      expect(engine.readRequestResult(follow.request), EngineResult.ok);
      engine
        ..setFollowTempo(channel: 2, follow: false)
        ..setPitchMode(mode: PitchMode.followsSpeed)
        ..setPitchMode(channel: 1, mode: PitchMode.unchanged);
      final s = engine.snapshot();
      expect(s.followTempo, isTrue);
      expect(s.pitchMode, PitchMode.followsSpeed);
      expect(s.tracks[2].followTempoOverride, isFalse);
      expect(s.tracks[1].pitchModeOverride, PitchMode.unchanged);
      expect(s.tracks[0].followTempoOverride, isNull);
      expect(s.tempoFollow, TempoFollowState.free); // no material
      engine.setFollowTempo(channel: 2);
      expect(engine.snapshot().tracks[2].followTempoOverride, isNull);
      expect(engine.stop(), EngineResult.ok);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      final fresh = engine.snapshot();
      expect(fresh.followTempo, isFalse);
      expect(fresh.pitchMode, PitchMode.unchanged);
      expect(fresh.tracks[1].pitchModeOverride, isNull);
    });

    test('peel is unavailable because the mock keeps no overdub layers', () {
      expect(engine.peel(), EngineResult.notRunning);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      final before = engine.snapshot();
      expect(engine.peel(channel: 2), EngineResult.invalid);
      expect(engine.snapshot().tracks, before.tracks);
      expect(before.tracks.first.peelDepth, 0);
    });

    test('a length edit is refused: the mock keeps no material', () {
      expect(engine.editLength(channel: 0, edit: LengthEdit.doubled), (
        result: EngineResult.notRunning,
        request: 0,
      ));
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      for (final edit in LengthEdit.values) {
        expect(engine.editLength(channel: 0, edit: edit), (
          result: EngineResult.invalid,
          request: 0,
        ));
      }
    });

    test('keeps no history to export; finalize needs a running engine', () {
      const history = TrackHistory([
        HistoryEntry(HistoryKind.layer),
      ], undoCount: 1);
      expect(engine.exportHistory(0), TrackHistory.none);
      expect(
        engine.finalizeHistory(0, history, imageLengths: const [8, 8]),
        EngineResult.notRunning,
      );
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(
        engine.finalizeHistory(0, history, imageLengths: const [8, 8]),
        EngineResult.ok,
      );
      expect(engine.exportHistory(0), TrackHistory.none);
    });

    test('restores exact internal tempo and clears an unset grid', () {
      expect(
        engine.restoreTempo(bpm: 120, source: TempoSource.tapped),
        EngineResult.notRunning,
      );
      engine.start(engine.defaultConfig);
      for (final source in [
        TempoSource.manual,
        TempoSource.tapped,
        TempoSource.derived,
      ]) {
        expect(engine.restoreTempo(bpm: 97.5, source: source), EngineResult.ok);
        expect(engine.snapshot().tempoBpm, 97.5);
        expect(engine.snapshot().tempoSource, source);
      }
      expect(
        engine.restoreTempo(bpm: 0, source: TempoSource.none),
        EngineResult.ok,
      );
      expect(engine.snapshot().tempoBpm, 0);
      expect(engine.snapshot().tempoSource, TempoSource.none);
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
      expect(engine.snapshot().tempoBpm, 0);
    });

    test('clears the tempo back to unset', () {
      expect(engine.clearTempo(), EngineResult.notRunning);
      engine.start(engine.defaultConfig);
      expect(engine.setTempo(97.5), EngineResult.ok);
      expect(engine.clearTempo(), EngineResult.ok);
      expect(engine.snapshot().tempoBpm, 0);
      expect(engine.snapshot().tempoSource, TempoSource.none);
    });

    test('defaults to 18 inputs and 20 outputs', () {
      expect(engine.defaultConfig.inputChannels, 18);
      expect(engine.defaultConfig.outputChannels, 20);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      final snapshot = engine.snapshot();
      expect(snapshot.inputChannels, 18);
      expect(snapshot.outputChannels, 20);
      expect(snapshot.isRunning, isTrue);
      expect(engine.deviceName, contains('18i20o'));
    });

    test('a latency path answers at once, with its request', () {
      engine.start(engine.defaultConfig);
      expect(
        engine.measureLatencyPath(
          output: 1,
          input: 0,
          amplitude: 0.25,
          request: 7,
        ),
        EngineResult.ok,
      );
      expect(engine.lastLatencyPath, (
        output: 1,
        input: 0,
        amplitude: 0.25,
        request: 7,
      ));
      final snapshot = engine.snapshot();
      expect(snapshot.latencyState, LatencyState.done);
      expect(snapshot.latencyRequest, 7);
    });

    test('a held measurement is cancelled by its own request only', () {
      engine
        ..start(engine.defaultConfig)
        ..holdLatencyMeasurement = true
        ..measureLatencyPath(output: 0, input: 0, amplitude: 0.25, request: 3);
      expect(engine.snapshot().latencyState, LatencyState.measuring);
      engine.cancelLatency(request: 2);
      expect(engine.snapshot().latencyState, LatencyState.measuring);
      engine.cancelLatency(request: 3);
      expect(engine.snapshot().latencyState, LatencyState.cancelled);
      expect(engine.snapshot().latencyRequest, 3);
    });

    test('a jack the interface has not got is refused', () {
      engine.start(engine.defaultConfig);
      for (final (output, input) in [
        (-1, 0),
        (engine.outputChannels, 0),
        (0, -1),
        (0, engine.inputChannels),
      ]) {
        expect(
          engine.measureLatencyPath(
            output: output,
            input: input,
            amplitude: 0.25,
            request: 1,
          ),
          EngineResult.invalid,
        );
      }
      expect(
        engine.measureLatencyPath(
          output: 0,
          input: latencyLoopbackInput,
          amplitude: 0.25,
          request: 1,
        ),
        EngineResult.ok,
      );
    });

    test('an amplitude outside (0, 0.5] is refused', () {
      engine.start(engine.defaultConfig);
      for (final amplitude in [0.0, 0.6]) {
        expect(
          engine.measureLatencyPath(
            output: 0,
            input: 0,
            amplitude: amplitude,
            request: 1,
          ),
          EngineResult.invalid,
        );
      }
    });

    test('enumerates a duplex mock device', () {
      final devices = engine.enumerateDevices();
      expect(devices, hasLength(2));
      expect(
        devices.map((d) => d.id).toSet(),
        equals({MockAudioEngine.deviceId}),
      );
      // The mock does not probe per-device channel counts, so they read 0
      // (unknown) — matching the native miniaudio enumeration path.
      for (final device in devices) {
        expect(device.inputChannels, 0);
        expect(device.outputChannels, 0);
      }
    });

    test(
      'master gain defaults to unity, clamps, and surfaces in the snapshot',
      () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().masterGain, 1);

        expect(engine.setMasterGain(0.25), EngineResult.ok);
        expect(engine.snapshot().masterGain, closeTo(0.25, 1e-6));

        // Out-of-range values clamp to 0..1, mirroring the native engine.
        engine.setMasterGain(-1);
        expect(engine.snapshot().masterGain, 0);
        engine.setMasterGain(2);
        expect(engine.snapshot().masterGain, 1);
      },
    );

    test('a fresh start resets the master gain to unity', () {
      engine
        ..start(engine.defaultConfig)
        ..setMasterGain(0.5)
        ..stop()
        ..start(engine.defaultConfig);
      expect(engine.snapshot().masterGain, 1);
    });

    test('setLaneVolume clamps to LE_MAX_GAIN (2.0), not 0..1, mirroring the '
        'native engine', () {
      engine.start(engine.defaultConfig);

      // A boost above unity is not clamped down to 1.0 — the native engine
      // allows up to LE_MAX_GAIN (+6 dB headroom), and the mock must match.
      expect(engine.setLaneVolume(1.5), EngineResult.ok);
      expect(engine.snapshot().tracks[0].lanes[0].volume, closeTo(1.5, 1e-6));

      // Out-of-range values clamp to 0..LE_MAX_GAIN, not 0..1.
      expect(engine.setLaneVolume(2.5), EngineResult.ok);
      expect(engine.snapshot().tracks[0].lanes[0].volume, closeTo(2, 1e-6));
      expect(engine.setLaneVolume(-1), EngineResult.ok);
      expect(engine.snapshot().tracks[0].lanes[0].volume, 0);
      // Part gain does not change the independent whole-track fader.
      expect(engine.snapshot().tracks[0].volume, 1);

      // The explicit (channel, lane) addressing path behaves identically.
      expect(engine.setLaneVolume(1.5, channel: 2), EngineResult.ok);
      expect(engine.snapshot().tracks[2].lanes[0].volume, closeTo(1.5, 1e-6));
      expect(engine.snapshot().tracks[2].volume, 1);
    });

    group('FX enable flags', () {
      test('records lane slot and chain enable calls while running', () {
        engine.start(engine.defaultConfig);

        expect(
          engine.setLaneFxEnabled(
            channel: 0,
            lane: 0,
            index: 2,
            enabled: false,
          ),
          EngineResult.ok,
        );
        expect(
          engine.setLaneFxChainEnabled(channel: 1, lane: 0, enabled: false),
          EngineResult.ok,
        );

        expect(engine.laneFxEnabledCalls, [
          (channel: 0, lane: 0, index: 2, enabled: false),
        ]);
        expect(engine.laneFxChainEnabledCalls, [
          (channel: 1, lane: 0, enabled: false),
        ]);
      });

      test('records monitor slot and chain enable calls while running', () {
        engine.start(engine.defaultConfig);

        expect(
          engine.setMonitorInputFxEnabled(input: 3, index: 1, enabled: false),
          EngineResult.ok,
        );
        expect(
          engine.setMonitorInputFxChainEnabled(input: 3, enabled: true),
          EngineResult.ok,
        );

        expect(engine.monitorInputFxEnabledCalls, [
          (input: 3, index: 1, enabled: false),
        ]);
        expect(engine.monitorInputFxChainEnabledCalls, [
          (input: 3, enabled: true),
        ]);
      });

      test(
        'accepts enable calls while stopped (works-while-stopped contract)',
        () {
          // The native setters are direct atomic stores that succeed whether
          // or not the device runs; the mock mirrors that contract.
          expect(
            engine.setLaneFxEnabled(
              channel: 0,
              lane: 0,
              index: 0,
              enabled: false,
            ),
            EngineResult.ok,
          );
          expect(
            engine.setLaneFxChainEnabled(channel: 0, lane: 0, enabled: false),
            EngineResult.ok,
          );
          expect(
            engine.setMonitorInputFxEnabled(input: 0, index: 0, enabled: false),
            EngineResult.ok,
          );
          expect(
            engine.setMonitorInputFxChainEnabled(input: 0, enabled: false),
            EngineResult.ok,
          );
          expect(engine.laneFxEnabledCalls, hasLength(1));
          expect(engine.laneFxChainEnabledCalls, hasLength(1));
          expect(engine.monitorInputFxEnabledCalls, hasLength(1));
          expect(engine.monitorInputFxChainEnabledCalls, hasLength(1));
        },
      );

      test('rejects out-of-range arguments, recording nothing', () {
        expect(
          engine.setLaneFxEnabled(
            channel: -1,
            lane: 0,
            index: 0,
            enabled: false,
          ),
          EngineResult.invalid,
        );
        expect(
          engine.setLaneFxChainEnabled(channel: 0, lane: 99, enabled: false),
          EngineResult.invalid,
        );
        expect(
          engine.setMonitorInputFxEnabled(input: 0, index: 99, enabled: false),
          EngineResult.invalid,
        );
        expect(
          engine.setMonitorInputFxChainEnabled(input: -1, enabled: false),
          EngineResult.invalid,
        );
        expect(engine.laneFxEnabledCalls, isEmpty);
        expect(engine.laneFxChainEnabledCalls, isEmpty);
        expect(engine.monitorInputFxEnabledCalls, isEmpty);
        expect(engine.monitorInputFxChainEnabledCalls, isEmpty);
      });
    });

    group('Track-stage + output bus chains', () {
      test('ring-backed setters require the engine to be running', () {
        expect(
          engine.setTrackFx(channel: 0, index: 0, type: TrackEffectType.drive),
          EngineResult.notRunning,
        );
        expect(
          engine.setTrackFxCount(channel: 0, count: 1),
          EngineResult.notRunning,
        );
        expect(
          engine.setTrackFxParam(channel: 0, index: 0, param: 0, value: 0.5),
          EngineResult.notRunning,
        );
        expect(
          engine.setOutputFx(bus: 0, index: 0, type: TrackEffectType.reverb),
          EngineResult.notRunning,
        );
        expect(
          engine.setOutputFxCount(bus: 0, count: 1),
          EngineResult.notRunning,
        );
        expect(
          engine.setOutputFxParam(bus: 0, index: 0, param: 0, value: 0.5),
          EngineResult.notRunning,
        );

        engine.start(engine.defaultConfig);
        expect(
          engine.setTrackFx(channel: 0, index: 0, type: TrackEffectType.drive),
          EngineResult.ok,
        );
        expect(engine.setTrackFxCount(channel: 0, count: 1), EngineResult.ok);
        expect(
          engine.setOutputFx(bus: 0, index: 0, type: TrackEffectType.reverb),
          EngineResult.ok,
        );
        expect(engine.setOutputFxCount(bus: 0, count: 1), EngineResult.ok);
      });

      test("a parameter write past the slot type's width is refused, as "
          'the native setters refuse it', () {
        engine.start(engine.defaultConfig);
        final drive = TrackEffectType.drive.params.length;
        // An empty slot reads no cell.
        expect(
          engine.setTrackFxParam(channel: 0, index: 0, param: 0, value: 0.5),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackFx(channel: 0, index: 0, type: TrackEffectType.drive),
          EngineResult.ok,
        );
        expect(
          engine.setTrackFxParam(channel: 0, index: 0, param: 0, value: 0.5),
          EngineResult.ok,
        );
        expect(
          engine.setTrackFxParam(
            channel: 0,
            index: 0,
            param: drive,
            value: 0.5,
          ),
          EngineResult.invalid,
        );
        // A recipe sets the slots' types too.
        expect(
          engine.setFxRecipe(
            owner: FxOwner.lane,
            channel: 1,
            lane: 2,
            revision: 1,
            recipe: FxRecipe(
              slots: [FxRecipeSlot(type: TrackEffectType.drive)],
            ),
          ),
          EngineResult.ok,
        );
        expect(
          engine.setLaneFxParam(
            channel: 1,
            lane: 2,
            index: 0,
            param: drive - 1,
            value: 0.5,
          ),
          EngineResult.ok,
        );
        expect(
          engine.setLaneFxParam(
            channel: 1,
            lane: 2,
            index: 0,
            param: drive,
            value: 0.5,
          ),
          EngineResult.invalid,
        );
        expect(
          engine.setLaneFxParam(
            channel: 1,
            lane: 2,
            index: 1,
            param: 0,
            value: 0.5,
          ),
          EngineResult.invalid,
        );
        expect(
          engine.setAllTracksFxParam(index: 0, param: 0, value: 0.5),
          EngineResult.invalid,
        );
        expect(
          engine.setAllTracksFx(index: 0, type: TrackEffectType.drive),
          EngineResult.ok,
        );
        expect(
          engine.setAllTracksFxParam(index: 0, param: 0, value: 0.5),
          EngineResult.ok,
        );
        // A restart empties every slot, as configure does natively.
        engine
          ..stop()
          ..start(engine.defaultConfig);
        expect(
          engine.setTrackFxParam(channel: 0, index: 0, param: 0, value: 0.5),
          EngineResult.invalid,
        );
      });

      test('records enable calls, working while stopped', () {
        // Direct-store contract: no start() needed, calls are recorded.
        expect(
          engine.setTrackFxEnabled(channel: 1, index: 2, enabled: false),
          EngineResult.ok,
        );
        expect(
          engine.setTrackFxChainEnabled(channel: 1, enabled: false),
          EngineResult.ok,
        );
        expect(
          engine.setOutputFxEnabled(bus: 0, index: 3, enabled: false),
          EngineResult.ok,
        );
        expect(
          engine.setOutputFxChainEnabled(bus: 0, enabled: true),
          EngineResult.ok,
        );

        expect(engine.trackFxEnabledCalls, [
          (channel: 1, index: 2, enabled: false),
        ]);
        expect(engine.trackFxChainEnabledCalls, [(channel: 1, enabled: false)]);
        expect(engine.outputFxEnabledCalls, [
          (bus: 0, index: 3, enabled: false),
        ]);
        expect(engine.outputFxChainEnabledCalls, [(bus: 0, enabled: true)]);
      });

      test('rejects out-of-range enable arguments, recording nothing', () {
        expect(
          engine.setTrackFxEnabled(channel: -1, index: 0, enabled: false),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackFxEnabled(channel: 0, index: 99, enabled: false),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackFxChainEnabled(channel: 99, enabled: false),
          EngineResult.invalid,
        );
        expect(
          engine.setOutputFxEnabled(bus: 0, index: -1, enabled: false),
          EngineResult.invalid,
        );
        expect(engine.trackFxEnabledCalls, isEmpty);
        expect(engine.trackFxChainEnabledCalls, isEmpty);
        expect(engine.outputFxEnabledCalls, isEmpty);
      });
    });

    test("takes a track's own chain on the live input for a track there is, "
        'and the armed track or none (SEG-125)', () {
      for (final mode in MonitorThrough.values) {
        expect(
          engine.setTrackMonitorThrough(channel: 7, mode: mode),
          EngineResult.ok,
        );
        expect(
          engine.setTrackMonitorThrough(channel: 8, mode: mode),
          EngineResult.invalid,
        );
      }
      expect(engine.setArmedTrack(7), EngineResult.ok);
      expect(engine.setArmedTrack(null), EngineResult.ok);
      expect(engine.setArmedTrack(-1), EngineResult.invalid);
    });

    group('performance recording capture', () {
      test('requires the engine to be running', () {
        expect(
          engine.perfArm(
            PerfTarget(captureDir: 'test-capture', takeId: Uint8List(16)),
          ),
          EngineResult.notRunning,
        );
      });

      test('rejects an empty capture directory', () {
        engine.start(engine.defaultConfig);
        expect(
          engine.perfArm(PerfTarget(captureDir: '', takeId: Uint8List(16))),
          EngineResult.invalid,
        );
        expect(engine.snapshot().isPerfArmed, isFalse);
      });

      test('arms, disarms, and is idempotent both ways', () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().isPerfArmed, isFalse);

        expect(
          engine.perfArm(
            PerfTarget(captureDir: 'test-capture', takeId: Uint8List(16)),
          ),
          EngineResult.ok,
        );
        expect(engine.snapshot().isPerfArmed, isTrue);
        expect(
          engine.perfArm(
            PerfTarget(captureDir: 'test-capture', takeId: Uint8List(16)),
          ),
          EngineResult.ok,
        ); // already armed: no-op

        expect(engine.perfDisarm(), EngineResult.ok);
        expect(engine.snapshot().isPerfArmed, isFalse);
        expect(engine.perfDisarm(), EngineResult.ok); // already disarmed: no-op
      });

      test('perfFrames advances while armed and stays 0 when disarmed', () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().perfFrames, 0);

        engine
          ..perfArm(
            PerfTarget(captureDir: 'test-capture', takeId: Uint8List(16)),
          )
          ..snapshot(); // advances frames by one buffer
        expect(engine.snapshot().perfFrames, greaterThan(0));

        engine.perfDisarm();
        final frozen = engine.snapshot().perfFrames;
        engine.snapshot();
        expect(engine.snapshot().perfFrames, frozen); // no longer advancing
      });

      test('the mock models no ring capacity: overruns stay 0', () {
        engine
          ..start(engine.defaultConfig)
          ..perfArm(
            PerfTarget(captureDir: 'test-capture', takeId: Uint8List(16)),
          );
        for (var i = 0; i < 5; i++) {
          engine.snapshot();
        }
        expect(engine.snapshot().perfOverruns, 0);
      });

      test('a fresh start disarms and resets frames', () {
        engine
          ..start(engine.defaultConfig)
          ..perfArm(
            PerfTarget(captureDir: 'test-capture', takeId: Uint8List(16)),
          )
          ..snapshot()
          ..stop()
          ..start(engine.defaultConfig);
        final snapshot = engine.snapshot();
        expect(snapshot.isPerfArmed, isFalse);
        expect(snapshot.perfFrames, 0);
      });
    });

    test('reflects lane routing in snapshots', () {
      engine
        ..start(engine.defaultConfig)
        ..setLaneInput(channel: 0, lane: 0, inputChannel: 5)
        ..setLaneOutput(channel: 0, lane: 0, mask: 0x40);

      final lane = engine.snapshot().tracks[0].lanes.first;
      expect(lane.inputChannel, 5);
      expect(lane.outputMask, 0x40);
    });

    group('Mixer facts (slice 3)', () {
      test('ring-backed setters require the engine to be running', () {
        expect(engine.setLanePan(pan: 0.5), EngineResult.notRunning);
        expect(
          engine.setTrackSolo(channel: 0, solo: true),
          EngineResult.notRunning,
        );
        expect(
          engine.setMonitorInputPan(input: 0, pan: 0.5),
          EngineResult.notRunning,
        );
      });

      test('setLanePan surfaces per lane in the snapshot, clamped', () {
        engine
          ..start(engine.defaultConfig)
          ..setLaneCount(channel: 1, count: 2)
          ..setLanePan(pan: -0.5, channel: 1)
          ..setLanePan(pan: 7, channel: 1, lane: 1);

        final lanes = engine.snapshot().tracks[1].lanes;
        expect(lanes[0].pan, closeTo(-0.5, 1e-9));
        expect(lanes[1].pan, 1);
        // Untouched lanes stay centred.
        expect(engine.snapshot().tracks[0].lanes.first.pan, 0);
      });

      test('setLanePan rejects an out-of-range channel or lane', () {
        engine.start(engine.defaultConfig);
        expect(engine.setLanePan(pan: 0, channel: -1), EngineResult.invalid);
        expect(engine.setLanePan(pan: 0, channel: 99), EngineResult.invalid);
        expect(engine.setLanePan(pan: 0, lane: -1), EngineResult.invalid);
        expect(
          engine.setLanePan(pan: 0, lane: kMaxLanes),
          EngineResult.invalid,
        );
      });

      test('setTrackSolo surfaces per track, independent of mute', () {
        engine
          ..start(engine.defaultConfig)
          ..setLaneMute(muted: true, channel: 2)
          ..setTrackSolo(channel: 2, solo: true);

        var tracks = engine.snapshot().tracks;
        expect(tracks[2].solo, isTrue);
        expect(tracks[2].muted, isTrue);
        expect(tracks[0].solo, isFalse);

        engine.setTrackSolo(channel: 2, solo: false);
        tracks = engine.snapshot().tracks;
        expect(tracks[2].solo, isFalse);
        expect(tracks[2].muted, isTrue, reason: 'un-solo leaves mute alone');
      });

      test('setTrackSolo rejects an out-of-range channel', () {
        engine.start(engine.defaultConfig);
        expect(
          engine.setTrackSolo(channel: -1, solo: true),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackSolo(channel: 99, solo: true),
          EngineResult.invalid,
        );
      });

      test('setInputTrim works while stopped and reads back per input', () {
        // Direct-store contract: no start() needed. The snapshot carries no
        // trim, so the mock's read-back seam is the only window onto it.
        expect(engine.setInputTrim(input: 3, gain: 2), EngineResult.ok);
        expect(engine.inputTrimOf(input: 3), closeTo(2, 1e-9));
        expect(engine.inputTrimOf(input: 0), 1, reason: 'default unity');

        // ...and it holds across a start.
        engine.start(engine.defaultConfig);
        expect(engine.inputTrimOf(input: 3), closeTo(2, 1e-9));
      });

      test('setInputTrim clamps to 0..+12 dB and lands NaN on silence', () {
        engine
          ..setInputTrim(input: 0, gain: 100)
          ..setInputTrim(input: 1, gain: -3)
          ..setInputTrim(input: 2, gain: double.nan);
        expect(engine.inputTrimOf(input: 0), closeTo(3.98107, 1e-4));
        expect(engine.inputTrimOf(input: 1), 0);
        expect(engine.inputTrimOf(input: 2), 0);
      });

      test('setInputTrim rejects an out-of-range input', () {
        expect(engine.setInputTrim(input: -1, gain: 1), EngineResult.invalid);
        expect(
          engine.setInputTrim(input: kMaxChannels, gain: 1),
          EngineResult.invalid,
        );
        expect(engine.inputTrimOf(input: -1), 1);
        expect(engine.inputTrimOf(input: kMaxChannels), 1);
      });

      test('setMonitorInputPan round-trips, clamped, per input', () {
        engine
          ..start(engine.defaultConfig)
          ..setMonitorInputPan(input: 4, pan: 0.25)
          ..setMonitorInputPan(input: 17, pan: -9);
        expect(engine.monitorInputPan(input: 4), closeTo(0.25, 1e-9));
        expect(engine.monitorInputPan(input: 17), -1);
        expect(engine.monitorInputPan(input: 0), 0);
      });

      test('setMonitorInputPan rejects an out-of-range input', () {
        engine.start(engine.defaultConfig);
        expect(
          engine.setMonitorInputPan(input: -1, pan: 0),
          EngineResult.invalid,
        );
        expect(
          engine.setMonitorInputPan(input: kMaxMonitoredInputs, pan: 0),
          EngineResult.invalid,
        );
        expect(engine.monitorInputPan(input: -1), 0);
      });

      test('the mock meters nothing, one entry per negotiated channel', () {
        expect(engine.snapshot().inputPeaks, isEmpty, reason: 'no device');
        expect(engine.snapshot().monitorPeaks, isEmpty);
        expect(engine.snapshot().outputPeaks, isEmpty);

        engine
          ..start(engine.defaultConfig)
          ..setTrackSolo(channel: 0, solo: true);
        final snapshot = engine.snapshot();
        expect(snapshot.inputPeaks, hasLength(snapshot.inputChannels));
        expect(snapshot.monitorPeaks, hasLength(snapshot.inputChannels));
        expect(snapshot.outputPeaks, hasLength(snapshot.outputChannels));
        expect(snapshot.inputPeaks, everyElement(0));
        expect(snapshot.monitorPeaks, everyElement(0));
        expect(snapshot.outputPeaks, everyElement(0));
        expect(snapshot.tracks[0].peakL, 0);
        expect(snapshot.tracks[0].peakR, 0);
      });

      test('the output bus setters are direct stores that clamp, and the '
          'snapshot publishes one entry per destination (slice 3b)', () {
        // Direct stores: they answer while stopped. The values themselves do
        // not survive the start — a (re)start resets every destination, like
        // the native configure, and the repository is what replays them.
        expect(engine.setOutputLevel(bus: 1, level: 2), EngineResult.ok);
        expect(engine.snapshot().outputBusCount, 0, reason: 'no device');
        expect(engine.snapshot().outputLevels, isEmpty);

        engine.start(engine.defaultConfig);
        expect(engine.snapshot().outputLevels[1], 1, reason: 'reset by start');

        engine
          ..setOutputLevel(bus: 1, level: 2)
          ..setOutputMute(bus: 0, muted: true)
          ..setOutputMono(bus: 1, mono: true)
          ..setOutputBalance(bus: 0, balance: -3)
          ..setOutputLevel(bus: 0, level: double.nan);
        final snapshot = engine.snapshot();
        expect(snapshot.outputBusCount, (snapshot.outputChannels + 1) ~/ 2);
        expect(snapshot.outputLevels[1], 1, reason: 'clamped from 2');
        expect(snapshot.outputLevels[0], 0, reason: 'NaN lands on silence');
        expect(snapshot.outputMuted[0], isTrue);
        expect(snapshot.outputMono[1], isTrue);
        expect(snapshot.outputBalances[0], -1, reason: 'clamped from -3');
      });

      test('the output bus setters reject a bus the engine cannot address', () {
        expect(engine.setOutputLevel(bus: -1, level: 1), EngineResult.invalid);
        expect(
          engine.setOutputMute(bus: kMaxOutputBuses, muted: true),
          EngineResult.invalid,
        );
        expect(engine.setOutputMono(bus: 99, mono: true), EngineResult.invalid);
        expect(
          engine.setOutputBalance(bus: -5, balance: 0),
          EngineResult.invalid,
        );
      });

      test('cutSound needs a running engine and advances tailResetRev', () {
        expect(engine.cutSound(), EngineResult.notRunning);
        engine.start(engine.defaultConfig);
        final before = engine.snapshot().tailResetRev;
        expect(engine.cutSound(), EngineResult.ok);
        expect(engine.cutSoundCalls, 1);
        expect(engine.snapshot().tailResetRev, before + 1);
      });

      test('the snapshot names the destination a capture would read', () {
        expect(engine.snapshot().perfCaptureBus, -1, reason: 'no device');
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().perfCaptureBus, 0);
      });

      test('the output chain setters are per destination and reject a bus '
          'the engine cannot address', () {
        engine.start(engine.defaultConfig);
        expect(
          engine.setOutputFxEnabled(bus: 1, index: 0, enabled: false),
          EngineResult.ok,
        );
        expect(
          engine.setOutputFxEnabled(
            bus: kMaxOutputBuses,
            index: 0,
            enabled: false,
          ),
          EngineResult.invalid,
        );
        expect(
          engine.setOutputFxChainEnabled(bus: -1, enabled: false),
          EngineResult.invalid,
        );
        expect(engine.outputFxEnabledCalls, [
          (bus: 1, index: 0, enabled: false),
        ]);
      });

      test('the capture policy is frozen per take: the snapshot reports the '
          "armed take's policy while armed and the pending one otherwise", () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().perfFollowOutput, isFalse);
        expect(engine.setPerfFollowOutput(follow: true), EngineResult.ok);
        expect(engine.snapshot().perfFollowOutput, isTrue);
        expect(
          engine.perfArm(PerfTarget(captureDir: 'take', takeId: Uint8List(16))),
          EngineResult.ok,
        );
        engine.setPerfFollowOutput(follow: false); // too late for this take
        expect(engine.snapshot().perfFollowOutput, isTrue);
        engine.perfDisarm();
        expect(engine.snapshot().perfFollowOutput, isFalse);
      });

      test('the capture policy is a preference: it survives a restart, '
          'unlike the destinations a (re)start resets', () {
        engine
          ..start(engine.defaultConfig)
          ..setPerfFollowOutput(follow: true)
          ..setOutputLevel(bus: 0, level: 0.5)
          ..setOutputMute(bus: 0, muted: true);
        expect(engine.snapshot().outputLevels[0], 0.5);
        engine
          ..stop()
          ..start(engine.defaultConfig);
        expect(engine.snapshot().perfFollowOutput, isTrue);
        expect(engine.snapshot().outputLevels[0], 1);
        expect(engine.snapshot().outputMuted[0], isFalse);
      });
    });

    group('TempoControl', () {
      test('every setter requires the engine to be running', () {
        expect(engine.setTempo(120), EngineResult.notRunning);
        expect(engine.setTimeSignature(4, 4), EngineResult.notRunning);
        expect(engine.tapTempo(), EngineResult.notRunning);
        expect(engine.setSyncTempo(on: false), EngineResult.notRunning);
        expect(
          engine.setRecordTimingSettings(
            defaultTiming: RecordTiming.immediately,
            rememberedDivision: GridDivision.bar,
            trackOverrides: const {},
            editMask: 1,
          ),
          EngineResult.notRunning,
        );
        expect(engine.setClickMode(ClickMode.rec), EngineResult.notRunning);
        expect(engine.setClickOutput(0x3), EngineResult.notRunning);
        expect(engine.setClickVolume(0.5), EngineResult.notRunning);
        expect(
          engine.setRecordStartSettings(
            countInBars: 2,
            soundStart: false,
            editKind: RecordStartEditKind.countIn,
          ),
          EngineResult.notRunning,
        );
        expect(
          engine.setTrackLengthPreset(channel: 0, bars: 4),
          EngineResult.notRunning,
        );
      });

      test('snapshot defaults to the grid-off state', () {
        engine.start(engine.defaultConfig);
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
      });

      test('setTempo sets the value, source, and clamps to 30..300', () {
        engine.start(engine.defaultConfig);
        expect(engine.setTempo(140), EngineResult.ok);
        var s = engine.snapshot();
        expect(s.tempoBpm, closeTo(140, 1e-6));
        expect(s.tempoSource, TempoSource.manual);

        engine.setTempo(10);
        s = engine.snapshot();
        expect(s.tempoBpm, 30);

        engine.setTempo(1000);
        s = engine.snapshot();
        expect(s.tempoBpm, 300);
      });

      test('setTimeSignature accepts a valid signature and rejects an '
          'invalid one', () {
        engine.start(engine.defaultConfig);
        expect(engine.setTimeSignature(7, 4), EngineResult.ok);
        var s = engine.snapshot();
        expect(s.tsNum, 7);
        expect(s.tsDen, 4);

        expect(engine.setTimeSignature(15, 8), EngineResult.ok);
        s = engine.snapshot();
        expect(s.tsNum, 15);
        expect(s.tsDen, 8);

        // 2/8 and 8/4 are not among the 17 Sheeran-verified signatures.
        expect(engine.setTimeSignature(2, 8), EngineResult.invalid);
        expect(engine.setTimeSignature(8, 4), EngineResult.invalid);
        // A rejected signature does not change the published state.
        expect(engine.snapshot().tsNum, 15);
        expect(engine.snapshot().tsDen, 8);
      });

      test('tapTempo ignores a lone first tap', () {
        engine.start(engine.defaultConfig);
        expect(engine.tapTempo(), EngineResult.ok);
        final s = engine.snapshot();
        expect(s.tempoBpm, 0);
        expect(s.tempoSource, TempoSource.none);
      });

      test('two taps within the 30..300 BPM window set the tempo', () async {
        engine
          ..start(engine.defaultConfig)
          ..tapTempo();
        // ~120 BPM: a 500 ms tap interval (bpm in 30..300 needs an interval
        // in 200..2000 ms).
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(engine.tapTempo(), EngineResult.ok);
        final s = engine.snapshot();
        expect(s.tempoSource, TempoSource.tapped);
        expect(s.tempoBpm, greaterThan(0));
      });

      test('a fresh start clears the pending tap pair', () async {
        engine
          ..start(engine.defaultConfig)
          ..tapTempo()
          ..stop()
          ..start(engine.defaultConfig);
        // The pending first tap from before the restart must not pair with
        // this one (mirrors engine.c resetting has_tap on every configure).
        expect(engine.tapTempo(), EngineResult.ok);
        expect(engine.snapshot().tempoSource, TempoSource.none);
      });

      test('setSyncTempo toggles and surfaces in the snapshot', () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().syncTempo, isTrue);
        expect(engine.setSyncTempo(on: false), EngineResult.ok);
        expect(engine.snapshot().syncTempo, isFalse);
      });

      test('record timing memory surfaces in the snapshot', () {
        engine.start(engine.defaultConfig);
        expect(
          engine.setRecordTimingSettings(
            defaultTiming: RecordTiming.immediately,
            rememberedDivision: GridDivision.eighth,
            trackOverrides: const {},
            editMask: 1,
          ),
          EngineResult.ok,
        );
        expect(engine.snapshot().quantizeDiv, GridDivision.eighth);
      });

      test('setClickMode surfaces in the snapshot', () {
        engine.start(engine.defaultConfig);
        expect(engine.setClickMode(ClickMode.playRec), EngineResult.ok);
        expect(engine.snapshot().clickMode, ClickMode.playRec);
      });

      test('setClickOutput surfaces in the snapshot', () {
        engine.start(engine.defaultConfig);
        expect(engine.setClickOutput(0x6), EngineResult.ok);
        expect(engine.snapshot().clickMask, 0x6);
      });

      test('setClickVolume clamps to LE_MAX_GAIN (2.0), not 0..1, mirroring '
          'the native engine', () {
        engine.start(engine.defaultConfig);
        expect(engine.setClickVolume(1.5), EngineResult.ok);
        expect(engine.snapshot().clickVolume, closeTo(1.5, 1e-6));

        engine.setClickVolume(2.5);
        expect(engine.snapshot().clickVolume, closeTo(2, 1e-6));
        engine.setClickVolume(-1);
        expect(engine.snapshot().clickVolume, 0);
      });

      test(
        'record-start pair accepts supported bars and rejects other values',
        () {
          engine.start(engine.defaultConfig);
          expect(
            engine.setRecordStartSettings(
              countInBars: 2,
              soundStart: false,
              editKind: RecordStartEditKind.countIn,
            ),
            EngineResult.ok,
          );
          expect(engine.snapshot().countInBars, 2);

          expect(
            engine.setRecordStartSettings(
              countInBars: 0,
              soundStart: false,
              editKind: RecordStartEditKind.countIn,
            ),
            EngineResult.ok,
          );
          expect(engine.snapshot().countInBars, 0);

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
              countInBars: 65,
              soundStart: false,
              editKind: RecordStartEditKind.countIn,
            ),
            EngineResult.invalid,
          );
          // A rejected value does not change the published state.
          expect(engine.snapshot().countInBars, 0);
        },
      );

      test('setTrackLengthPreset accepts 0..LE_LENGTH_PRESET_MAX_BARS and '
          'rejects beyond', () {
        engine.start(engine.defaultConfig);
        expect(
          engine.setTrackLengthPreset(channel: 0, bars: 4),
          EngineResult.ok,
        );
        expect(engine.snapshot().tracks[0].lengthPresetBars, 4);

        expect(
          engine.setTrackLengthPreset(channel: 0, bars: 0),
          EngineResult.ok,
        );
        expect(engine.snapshot().tracks[0].lengthPresetBars, 0);

        expect(
          engine.setTrackLengthPreset(channel: 0, bars: -1),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackLengthPreset(channel: 0, bars: 65),
          EngineResult.invalid,
        );
        // A rejected value does not change the published state.
        expect(engine.snapshot().tracks[0].lengthPresetBars, 0);
      });

      test('setTrackLengthPreset rejects an out-of-range channel', () {
        engine.start(engine.defaultConfig);
        final outOfRange = engine.snapshot().tracks.length;
        expect(
          engine.setTrackLengthPreset(channel: outOfRange, bars: 4),
          EngineResult.invalid,
        );
        expect(
          engine.setTrackLengthPreset(channel: -1, bars: 4),
          EngineResult.invalid,
        );
      });

      test(
        'preset vector validates all values before changing tracks or mode',
        () {
          engine.start(engine.defaultConfig);
          final count = engine.snapshot().tracks.length;
          expect(
            engine.setTrackLengthPresets(List.filled(count, 4)),
            EngineResult.ok,
          );
          final invalid = List.filled(count, 8)..[count - 1] = 65;
          expect(
            engine.setLooperModeWithPresets(LooperMode.free, invalid),
            EngineResult.invalid,
          );
          expect(engine.snapshot().looperMode, LooperMode.multi);
          expect(
            engine.snapshot().tracks.every(
              (track) => track.lengthPresetBars == 4,
            ),
            isTrue,
          );
          expect(engine.setTrackLengthPresets([8]), EngineResult.invalid);
          expect(
            engine.setLooperModeWithPresets(
              LooperMode.free,
              List.filled(count, 8),
            ),
            EngineResult.ok,
          );
          expect(engine.snapshot().looperMode, LooperMode.free);
          expect(
            engine.snapshot().tracks.every(
              (track) => track.lengthPresetBars == 8,
            ),
            isTrue,
          );
        },
      );

      test('setTrackLengthPreset is per-track', () {
        engine
          ..start(engine.defaultConfig)
          ..setTrackLengthPreset(channel: 0, bars: 4)
          ..setTrackLengthPreset(channel: 1, bars: 8);
        final tracks = engine.snapshot().tracks;
        expect(tracks[0].lengthPresetBars, 4);
        expect(tracks[1].lengthPresetBars, 8);
        expect(tracks[2].lengthPresetBars, 0);
      });

      test('tempo grid settings persist across stop/start', () {
        engine
          ..start(engine.defaultConfig)
          ..setTempo(150)
          ..setClickMode(ClickMode.rec)
          ..setRecordStartSettings(
            countInBars: 2,
            soundStart: false,
            editKind: RecordStartEditKind.countIn,
          )
          ..stop()
          ..start(engine.defaultConfig);
        final s = engine.snapshot();
        // Unlike masterGain (reset to unity on every fresh start), the tempo
        // grid + click settings are SEEDED ONCE and persist across
        // start/stop — mirrors engine.c:552-571.
        expect(s.tempoBpm, closeTo(150, 1e-6));
        expect(s.clickMode, ClickMode.rec);
        expect(s.countInBars, 2);
      });
    });

    group('LooperModeControl', () {
      test('setLooperMode requires the engine to be running', () {
        expect(engine.setLooperMode(LooperMode.sync), EngineResult.notRunning);
      });

      test('snapshot defaults to multi', () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().looperMode, LooperMode.multi);
      });

      test('setLooperMode surfaces in the snapshot', () {
        engine.start(engine.defaultConfig);
        expect(engine.setLooperMode(LooperMode.band), EngineResult.ok);
        expect(engine.snapshot().looperMode, LooperMode.band);
      });

      test('looper mode persists across stop/start', () {
        // Seeded once (mirrors the tempo grid settings), not reset to the
        // default on every fresh start.
        engine
          ..start(engine.defaultConfig)
          ..setLooperMode(LooperMode.free)
          ..stop()
          ..start(engine.defaultConfig);
        expect(engine.snapshot().looperMode, LooperMode.free);
      });

      test('crownPrimary requires the engine to be running', () {
        expect(engine.crownPrimary(channel: 0), EngineResult.notRunning);
      });

      test('snapshot defaults to no primary track (-1)', () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().primaryTrack, -1);
      });

      test('crownPrimary surfaces in the snapshot', () {
        engine.start(engine.defaultConfig);
        expect(engine.crownPrimary(channel: 2), EngineResult.ok);
        expect(engine.snapshot().primaryTrack, 2);
      });

      test('setRhythmTracks surfaces in the snapshot', () {
        expect(engine.snapshot().rhythmMask, 1);
        expect(engine.setRhythmTracks(mask: 0x6), EngineResult.ok);
        expect(engine.snapshot().rhythmMask, 0x6);
      });

      test('crownPrimary rejects an out-of-range channel', () {
        engine.start(engine.defaultConfig);
        final outOfRange = engine.snapshot().tracks.length;
        expect(engine.crownPrimary(channel: outOfRange), EngineResult.invalid);
        expect(engine.crownPrimary(channel: -1), EngineResult.invalid);
      });

      test('the crown persists across stop/start (D18, no un-crown call)', () {
        engine
          ..start(engine.defaultConfig)
          ..crownPrimary(channel: 3)
          ..stop()
          ..start(engine.defaultConfig);
        expect(engine.snapshot().primaryTrack, 3);
      });

      test('setOneShot requires the engine to be running', () {
        expect(
          engine.setOneShot(channel: 0, oneShot: true),
          EngineResult.notRunning,
        );
      });

      test('snapshot defaults every track to one-shot off', () {
        engine.start(engine.defaultConfig);
        expect(engine.snapshot().tracks.every((t) => !t.oneShot), isTrue);
      });

      test('setOneShot surfaces per-track in the snapshot', () {
        engine
          ..start(engine.defaultConfig)
          ..setOneShot(channel: 0, oneShot: true)
          ..setOneShot(channel: 1, oneShot: false);
        final tracks = engine.snapshot().tracks;
        expect(tracks[0].oneShot, isTrue);
        expect(tracks[1].oneShot, isFalse);
        expect(tracks[2].oneShot, isFalse);
      });

      test('setOneShot rejects an out-of-range channel', () {
        engine.start(engine.defaultConfig);
        final outOfRange = engine.snapshot().tracks.length;
        expect(
          engine.setOneShot(channel: outOfRange, oneShot: true),
          EngineResult.invalid,
        );
      });
    });

    group('plugin scan stub', () {
      test('returns no results before a scan begins', () {
        expect(engine.scanResults(), isEmpty);
        expect(engine.scanPoll(), PluginScanProgress.empty);
      });

      test('returns the deterministic fixed list after scanBegin', () {
        expect(engine.scanBegin(), EngineResult.ok);
        final progress = engine.scanPoll();
        expect(progress.done, isTrue);
        expect(progress.found, MockAudioEngine.mockScanResults.length);

        final results = engine.scanResults();
        expect(results, MockAudioEngine.mockScanResults);
        expect(results.where((d) => d.isAvailable).length, 2);
        expect(results.where((d) => !d.isAvailable).length, 1);
      });

      test('cancel clears the started state', () {
        engine.scanBegin();
        expect(engine.scanCancel(), EngineResult.ok);
        expect(engine.scanResults(), isEmpty);
      });
    });

    group('plugin slot stub', () {
      test('setLanePlugin returns a handle carrying the plugin id', () {
        final handle = engine.setLanePlugin(
          channel: 0,
          lane: 1,
          index: 2,
          pluginId: 'com.acme.reverb',
        );
        expect(handle, isA<MockPluginSlotHandle>());
        expect((handle! as MockPluginSlotHandle).pluginId, 'com.acme.reverb');
      });

      test('setMonitorPlugin returns a handle', () {
        final handle = engine.setMonitorPlugin(
          input: 3,
          index: 0,
          pluginId: 'com.acme.delay',
        );
        expect(handle, isA<MockPluginSlotHandle>());
        expect((handle! as MockPluginSlotHandle).pluginId, 'com.acme.delay');
      });

      test('clear calls return ok', () {
        expect(
          engine.clearLanePlugin(channel: 0, lane: 0, index: 0),
          EngineResult.ok,
        );
        expect(engine.clearMonitorPlugin(input: 0, index: 0), EngineResult.ok);
      });

      test('enumerates three deterministic automatable params', () {
        final slot = engine.setLanePlugin(
          channel: 0,
          lane: 0,
          index: 0,
          pluginId: 'com.acme.reverb',
        )!;
        final params = engine.pluginParamInfos(slot);
        expect(params, hasLength(3));
        expect(params.map((p) => p.id), [100, 200, 300]);
        expect(params.every((p) => p.isUserVisible), isTrue);
      });

      test('paramGet returns the default until a set, then the new value', () {
        final slot = engine.setMonitorPlugin(
          input: 0,
          index: 0,
          pluginId: 'com.acme.delay',
        )!;
        expect(engine.pluginParamGet(slot, 100), 0.5);
        expect(engine.pluginParamSet(slot, 100, 0.8), EngineResult.ok);
        expect(engine.pluginParamGet(slot, 100), 0.8);
        // A second handle is an independent slot — unaffected by the set above.
        final other = engine.setMonitorPlugin(
          input: 1,
          index: 0,
          pluginId: 'com.acme.delay',
        )!;
        expect(engine.pluginParamGet(other, 100), 0.5);
      });

      test('an unknown param id reports invalid and reads zero', () {
        final slot = engine.setLanePlugin(
          channel: 0,
          lane: 0,
          index: 0,
          pluginId: 'com.acme.reverb',
        )!;
        expect(engine.pluginParamSet(slot, 999, 0.5), EngineResult.invalid);
        expect(engine.pluginParamGet(slot, 999), 0);
      });

      test('paramValueText formats a known param and nulls an unknown', () {
        final slot = engine.setLanePlugin(
          channel: 0,
          lane: 0,
          index: 0,
          pluginId: 'com.acme.reverb',
        )!;
        // Param 100 carries the 'dB' unit; 200 is unitless.
        expect(engine.pluginParamValueText(slot, 100, 0.5), '0.50 dB');
        expect(engine.pluginParamValueText(slot, 200, 0.25), '0.25');
        expect(engine.pluginParamValueText(slot, 999, 0.5), isNull);
      });
    });

    test('exportTrackLane returns an empty list (mock models no PCM)', () {
      expect(engine.exportTrackLane(0, 0), isEmpty);
    });

    test(
      'the audition plays an existing file as one second until stopped',
      () async {
        expect(
          (await engine.auditionStartFile('/absent.wav')).result,
          EngineResult.notRunning,
        );
        engine.start(engine.defaultConfig);
        expect(
          (await engine.auditionStartFile('/absent.wav')).result,
          EngineResult.invalid,
        );
        final dir = Directory.systemTemp.createTempSync('mock_audition');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/a.wav')..writeAsBytesSync([0]);
        final started = await engine.auditionStartFile(file.path);
        expect(started.result, EngineResult.ok);
        expect(started.frames, 48000);
        expect(started.rate, 48000);
        expect(
          (await engine.auditionStartFile(
            file.path,
            stillWanted: () => false,
          )).cancelled,
          isTrue,
        );
        expect(engine.auditionState().playing, isTrue);
        expect(engine.auditionState().outputs, (1 << 20) - 1);
        expect(engine.auditionStop(), EngineResult.ok);
        expect(engine.auditionState().playing, isFalse);
        expect(await engine.filePeaks(file.path, buckets: 4), [0, 0, 0, 0]);
        expect(await engine.filePeaks('/absent.wav', buckets: 4), isNull);
      },
    );

    test('the audition voice lives as the native one does', () async {
      engine.start(engine.defaultConfig);
      final dir = Directory.systemTemp.createTempSync('mock_audition');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/a.wav')..writeAsBytesSync([0]);
      Future<void> play() async => expect(
        (await engine.auditionStartFile(file.path)).result,
        EngineResult.ok,
      );

      // It advances a block per snapshot and ends after its last frame.
      await play();
      final frames = engine.auditionState().frames;
      engine.snapshot();
      expect(engine.auditionState().position, greaterThan(0));
      for (var i = 0; i < frames && engine.auditionState().playing; i++) {
        engine.snapshot();
      }
      expect(engine.auditionState().playing, isFalse);

      // A Cut sound ends it.
      await play();
      engine.cutSound();
      expect(engine.auditionState().playing, isFalse);

      // A performance arm ends it, and refuses a start while armed.
      await play();
      expect(
        engine.perfArm(PerfTarget(captureDir: dir.path, takeId: Uint8List(16))),
        EngineResult.ok,
      );
      expect(engine.auditionState().playing, isFalse);
      expect(
        (await engine.auditionStartFile(file.path)).result,
        EngineResult.alreadyRunning,
      );
      expect(engine.perfDisarm(), EngineResult.ok);

      // A stop and a start (a reconfigure) end it and bump the epoch.
      await play();
      final epoch = engine.auditionState().epoch;
      expect(engine.stop(), EngineResult.ok);
      expect(engine.auditionState().playing, isFalse);
      expect(engine.start(engine.defaultConfig), EngineResult.ok);
      expect(engine.auditionState().epoch, epoch + 1);

      // So does a reopen.
      await play();
      expect(engine.stop(), EngineResult.ok);
      expect(engine.reopen(engine.defaultConfig).result, EngineResult.ok);
      expect(engine.auditionState().playing, isFalse);
      expect(engine.auditionState().epoch, epoch + 2);
    });
  });
}
