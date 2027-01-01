import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/control/foot_fade_actions.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:segno_engine/segno_engine.dart' show PumpedNativeEngine;
import 'package:session_repository/session_repository.dart';
import 'package:session_repository/testing.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/test_log.dart';

void main() {
  group('confirmed Fade duration with actual native playback', () {
    test('Session captures native amount while live Fade continues', () async {
      final engine = PumpedNativeEngine();
      final looper = LooperRepository(
        engine: engine,
        ticker: const Stream.empty(),
      );
      addTearDown(looper.dispose);
      final directory = Directory.systemTemp.createTempSync('fade-session-');
      addTearDown(() => directory.deleteSync(recursive: true));
      expect(
        looper.startEngine(
          const EngineConfig(
            sampleRate: 8000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 1000,
          ),
        ),
        EngineResult.ok,
      );
      engine.pump(frames: 0);
      expect(
        engine.importTrack(0, Float32List.fromList(List.filled(128, .5))),
        le.EngineResult.ok,
      );
      expect(engine.commitSession(128, loopBeats: 0), le.EngineResult.ok);
      expect(engine.play(), le.EngineResult.ok);
      engine.pump(frames: 0);
      // Retain an earlier public projection while native audio advances.
      final earlierProjection = looper.state;
      expect(
        engine.toggleFade(channel: 0, seconds: 4).result,
        le.EngineResult.ok,
      );
      engine.pump(frames: 8000);
      expect(earlierProjection.tracks[0].fade.amount, 1);
      final sessions = SessionRepository(
        guards: GuardRegistry(),
        engine: engine,
        syncDirectory: (_) {},
      );
      final saved = await sessions.save(
        directory.path,
        settings: const SessionSettings(),
      );
      expect(saved.tracks.single.fadeAmount, closeTo(.75, 1e-6));
      final read = await sessions.read(directory.path);
      expect(read.session.tracks.single.fadeAmount, closeTo(.75, 1e-6));
      expect(await samplesOf(read.laneStems[(0, 0)]!.single), everyElement(.5));
      engine.pump(frames: 8000);
      final fade = engine.snapshot().tracks[0].fade;
      expect(fade.amount, closeTo(.5, 1e-6));
      expect(fade.target, 0);
      expect(fade.fullTravelSeconds, 4);
      expect(engine.exportTrack(0), everyElement(.5));
    });

    test('an edit changes only the next gesture full-travel rate', () async {
      final engine = PumpedNativeEngine();
      final repository = LooperRepository(
        engine: engine,
        ticker: const Stream.empty(),
      );
      final owner = FadeSettings(
        log: silentLog,
        repository: repository,
        settings: SettingsRepository(store: FakeKeyValueStore()),
        blocked: () => false,
        sessionBlocked: () => false,
      );
      addTearDown(repository.dispose);
      addTearDown(owner.close);
      await owner.load();
      await owner.setUnit(FadeUnit.seconds);
      expect(
        repository.startEngine(
          const EngineConfig(
            sampleRate: 8000,
            inputChannels: 1,
            outputChannels: 1,
            maxLoopFrames: 1000,
          ),
        ),
        EngineResult.ok,
      );
      // Drain repository startup commands before native import admission.
      engine.pump(frames: 0);
      expect(
        engine.importTrack(0, Float32List.fromList(List.filled(128, .5))),
        le.EngineResult.ok,
      );
      expect(engine.commitSession(128, loopBeats: 0), le.EngineResult.ok);
      expect(engine.play(), le.EngineResult.ok);
      engine.pump(frames: 0);
      final before = engine.snapshot().tracks[0];
      final first = repository.toggleFade(
        channel: 0,
        seconds: owner.confirmed.valueOf(0) / 1000,
      );
      engine.pump(frames: 8000);
      expect(await first, EngineResult.ok);
      final original = engine.snapshot().tracks[0].fade;
      expect(original.amount, closeTo(.75, 1 / 32000));
      await owner.setDefault(8000);
      expect(engine.snapshot().tracks[0].fade, original);
      engine.pump(frames: 8000);
      expect(engine.snapshot().tracks[0].fade.amount, closeTo(.5, 1 / 32000));
      expect(engine.snapshot().tracks[0].fade.fullTravelSeconds, 4);
      final second = repository.toggleFade(
        channel: 0,
        seconds: owner.confirmed.valueOf(0) / 1000,
      );
      engine.pump(frames: 8000);
      expect(await second, EngineResult.ok);
      final after = engine.snapshot().tracks[0];
      expect(after.fade.amount, closeTo(.625, 1 / 32000));
      expect(after.fade.target, 1);
      expect(after.fade.fullTravelSeconds, 8);
      // A single output sample is exactly known PCM times the current amount.
      engine.pump(frames: 1);
      expect(
        engine.snapshot().outputPeaks[0],
        closeTo(.5 * after.fade.amount, 1e-6),
      );
      expect(after.volume, before.volume);
      expect(after.undoDepth, before.undoDepth);
      expect(engine.exportTrack(0), everyElement(.5));
    });

    test('fades fired before the engine has answered the last one still leave '
        'every track at the same level (SEG-155)', () async {
      final engine = PumpedNativeEngine();
      final repository = LooperRepository(engine: engine);
      final owner = FadeSettings(
        log: silentLog,
        repository: repository,
        settings: SettingsRepository(store: FakeKeyValueStore()),
        blocked: () => false,
        sessionBlocked: () => false,
      );
      final actions = FootFadeActions(repository: repository, settings: owner);
      addTearDown(repository.dispose);
      addTearDown(owner.close);
      await owner.load();
      repository.startEngine(
        const EngineConfig(
          sampleRate: 8000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 80000,
        ),
      );
      engine.pump(frames: 0);
      for (final channel in [0, 1]) {
        expect(
          engine.importTrack(
            channel,
            Float32List.fromList(List.filled(8000, .5)),
          ),
          le.EngineResult.ok,
        );
      }
      expect(engine.commitSession(8000, loopBeats: 0), le.EngineResult.ok);
      expect(engine.play(), le.EngineResult.ok);
      engine.pump(frames: 8);

      Future<List<double>> after(List<Future<Object?>> fades) async {
        var waiting = true;
        final all = Future.wait(fades).whenComplete(() => waiting = false);
        while (waiting) {
          engine.pump(frames: 8);
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await all;
        return [
          for (final channel in [0, 1])
            engine.snapshot().tracks[channel].fade.target,
        ];
      }

      // Track 1 goes out alone; the stomp right after it takes track 2 out.
      expect(
        await after([
          actions.toggle(0),
          actions.toggleTogether([0, 1]),
        ]),
        [0, 0],
      );
      // Two stomps in a row: in, and out again.
      expect(
        await after([
          actions.toggleTogether([0, 1]),
          actions.toggleTogether([0, 1]),
        ]),
        [0, 0],
      );
      // In, then track 1 out, then the stomp takes track 2 out too.
      expect(
        await after([
          actions.toggleTogether([0, 1]),
          actions.toggle(0),
          actions.toggleTogether([0, 1]),
        ]),
        [0, 0],
      );
      // The audio thread answers nothing for longer than a fade waits: the
      // next stomp still leaves both tracks at one level, whatever was queued.
      await Future.wait([
        actions.toggle(0),
        actions.toggleTogether([0, 1]),
      ]);
      final targets = await after([
        actions.toggleTogether([0, 1]),
      ]);
      expect(targets.toSet(), hasLength(1));
    });

    test('in Loops a fade lasts passes of the track as it plays when it '
        'starts', () async {
      final engine = PumpedNativeEngine();
      final ticks = StreamController<void>.broadcast(sync: true);
      addTearDown(ticks.close);
      final repository = LooperRepository(engine: engine, ticker: ticks.stream);
      final states = repository.looperState.listen((_) {});
      addTearDown(states.cancel);
      final owner = FadeSettings(
        log: silentLog,
        repository: repository,
        settings: SettingsRepository(store: FakeKeyValueStore()),
        blocked: () => false,
        sessionBlocked: () => false,
      );
      final actions = FootFadeActions(repository: repository, settings: owner);
      addTearDown(repository.dispose);
      addTearDown(owner.close);
      await owner.load();
      repository.startEngine(
        const EngineConfig(
          sampleRate: 8000,
          inputChannels: 1,
          outputChannels: 1,
          maxLoopFrames: 80000,
        ),
      );
      engine.pump(frames: 0);
      expect(engine.setLooperMode(le.LooperMode.sync), le.EngineResult.ok);
      engine.pump(frames: 0);
      // Track 1 is one second, track 2 two of them; track 3 is empty.
      for (final (channel, frames) in [(0, 8000), (1, 16000)]) {
        expect(
          engine.importTrack(
            channel,
            Float32List.fromList(List.filled(frames, .5)),
          ),
          le.EngineResult.ok,
        );
      }
      expect(engine.commitSession(8000, loopBeats: 0), le.EngineResult.ok);
      expect(engine.play(), le.EngineResult.ok);
      engine.pump(frames: 0);
      ticks.add(null);
      expect(repository.passSeconds(0), 1);
      expect(repository.passSeconds(1), 2);
      expect(repository.passSeconds(2), isNull);

      Future<double> fade(int channel) async {
        final receipt = actions.toggle(channel);
        engine.pump(frames: 8);
        expect(await receipt, EngineResult.ok);
        return engine.snapshot().tracks[channel].fade.fullTravelSeconds;
      }

      expect(await fade(0), 1);
      expect(await fade(1), 2);
      expect(await actions.toggle(2), EngineResult.invalid);
      await owner.setDefault(0.5);
      await owner.setOverride(1, 8);
      expect(await fade(0), 0.5);
      expect(await fade(1), 16);

      // Half speed: a pass is twice as long, for the next fade only.
      final slower = repository.setSpeed(SpeedFactor.half);
      engine.pump(frames: 800);
      expect(await slower, EngineResult.ok);
      expect(engine.snapshot().tracks[1].fade.fullTravelSeconds, 16);
      expect(await fade(0), 1);
      expect(await fade(1), 32);
    });
  });
}
