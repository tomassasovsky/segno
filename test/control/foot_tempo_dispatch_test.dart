import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_tempo.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/click_mode.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/model/record_start.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

/// Takes the tempo commands and publishes them as the callback does.
class _Engine extends FakeAudioEngine {
  final tempos = <double>[];
  int clears = 0;
  le.EngineResult clearResult = le.EngineResult.ok;

  /// Holds the published tempo back, as one snapshot of latency does.
  bool lags = false;

  void tempo(double bpm) => nextSnapshot = nextSnapshot.copyWith(
    tempoBpm: bpm,
    tempoSource: bpm > 0 ? le.TempoSource.manual : le.TempoSource.none,
  );

  void follow(le.TempoFollowState state) =>
      nextSnapshot = nextSnapshot.copyWith(tempoFollow: state);

  void recording() => nextSnapshot = nextSnapshot.copyWith(
    tempoFollow: le.TempoFollowState.busy,
    tracks: [
      const TrackSnapshot(
        state: le.TrackState.recording,
        volume: 1,
        muted: false,
        lengthFrames: 0,
        undoDepth: 0,
        rms: 0,
        peak: 0,
      ),
      for (var channel = 1; channel < 8; channel++) const TrackSnapshot.empty(),
    ],
  );

  /// The tempo under which the loops would be too long, as the engine
  /// refuses it.
  double slowest = 0;
  le.EngineResult setTempoResult = le.EngineResult.ok;

  @override
  le.EngineResult setTempo(double bpm) {
    if (!setTempoResult.isOk) return setTempoResult;
    if (bpm < slowest) return le.EngineResult.capacity;
    tempos.add(bpm);
    if (!lags) tempo(bpm);
    return super.setTempo(bpm);
  }

  @override
  le.EngineResult clearTempo() {
    clears++;
    if (clearResult.isOk) tempo(0);
    return clearResult;
  }
}

class _Rig {
  new() {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      isRunning: true,
      devicePresent: true,
    );
    looper = LooperRepository(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    settings = SettingsRepository(store: FakeKeyValueStore());
    mix = testMixSettings(looper, settings: settings);
    persistence = FxChainPersistence(looper: looper);
    pedal = PedalRepository(link);
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    tempo = TempoSettings(
      repository: looper,
      settings: settings,
      log: silentLog,
    );
    control = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      looper: looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: mix,
      fxPersistence: persistence,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: looper,
        clickVolume: tempo.clickVolumeControl,
        clickMode: tempo.clickModeControl,
        recordStart: tempo.recordStartControl,
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      tempo: tempo,
      takeLocked: () => powerOffUp,
      tunerSettings: TunerSettings(settings: settings),
    );
    link.hello();
  }

  final engine = _Engine();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final TempoSettings tempo;
  late final ControlCubit control;

  /// The power-off route is up: takes and performance actions are locked.
  bool powerOffUp = false;

  /// Lets the repository poll the published snapshot.
  Future<void> poll() async {
    ticks.add(null);
    await _pump();
  }

  Future<void> down(PedalButton button) async {
    link.press(button, down: true);
    await _pump(const Duration(milliseconds: 5));
  }

  Future<void> up(PedalButton button) async {
    link.press(button, down: false);
    await _pump(const Duration(milliseconds: 5));
  }

  Future<void> tap(PedalButton button) async {
    await down(button);
    await up(button);
    await settle();
  }

  Future<void> hold(PedalButton button) async {
    await down(button);
    await _pump(control.state.holdThreshold + const Duration(milliseconds: 60));
    await up(button);
    await settle();
  }

  /// Lets a settings write land and the frame follow it.
  Future<void> settle() async {
    for (var i = 0; i < 6; i++) {
      await _pump(const Duration(milliseconds: 5));
      await poll();
    }
  }

  Future<void> close() async {
    await control.close();
    await tempo.close();
    await fade.close();
    await persistence.close();
    await mix.close();
    await pedal.dispose();
    performance.dispose();
    await looper.dispose();
    await ticks.close();
  }
}

Future<void> _pump([Duration duration = Duration.zero]) =>
    Future<void>.delayed(duration);

void main() {
  late _Rig rig;

  setUp(() async {
    rig = _Rig();
    await rig.control.load();
    await rig.tempo.load();
    rig.engine.tempo(100);
    await rig.settle();
    rig.control.setMode(InteractionMode.tempo);
    await _pump();
    rig.engine.tempos.clear();
  });

  tearDown(() => rig.close());

  test('Undo is 1 BPM slower on contact, and saved', () async {
    await rig.down(PedalButton.undo);
    expect(rig.engine.tempos, [99]);
    await rig.up(PedalButton.undo);
    await rig.settle();
    expect(rig.engine.tempos, [99]);
    expect(await rig.settings.loadTempoBpm(), 99);
  });

  test('Clear is 1 BPM faster, on release', () async {
    await rig.down(PedalButton.clear);
    expect(rig.engine.tempos, isEmpty);
    await rig.up(PedalButton.clear);
    expect(rig.engine.tempos, [101]);
    expect(rig.engine.clears, 0);
  });

  test('quick steps add up before the tempo reads back', () async {
    rig.engine.lags = true;
    await rig.tap(PedalButton.undo);
    await rig.tap(PedalButton.undo);
    await rig.tap(PedalButton.clear);
    expect(rig.engine.tempos, [99, 98, 99]);
  });

  test('steps, half and double build on each other before the tempo reads '
      'back', () async {
    rig.engine.lags = true;
    await rig.tap(PedalButton.track4);
    await rig.tap(PedalButton.undo);
    expect(rig.engine.tempos, [50, 49]);
    // The tempo catches up part of the way.
    rig.engine.tempo(50);
    await rig.settle();
    await rig.hold(PedalButton.track4);
    expect(rig.engine.tempos, [50, 49, 98]);
  });

  test('a half right after a step halves the stepped tempo', () async {
    rig.engine.lags = true;
    await rig.tap(PedalButton.clear);
    await rig.tap(PedalButton.track4);
    expect(rig.engine.tempos, [101, 50.5]);
  });

  test('quick changes from a limit read the tempo asked for', () async {
    rig.engine.tempo(300);
    await rig.settle();
    rig.engine.lags = true;
    await rig.tap(PedalButton.track4);
    await rig.tap(PedalButton.clear);
    // Doubled, 151 would pass 300.
    await rig.hold(PedalButton.track4);
    expect(rig.engine.tempos, [150, 151]);
    expect(rig.control.state.footTempoFailure, 0);
  });

  test('a fractional tempo read back in single precision counts', () async {
    rig.engine.tempo(100.1);
    await rig.settle();
    rig.engine.lags = true;
    await rig.tap(PedalButton.undo);
    await rig.tap(PedalButton.undo);
    rig.engine.tempo((Float32List(1)..[0] = 99.1)[0]);
    await rig.settle();
    await rig.tap(PedalButton.undo);
    expect(rig.engine.tempos, [99.1, 98.1, 97.1]);
  });

  test('a tap or a clear drops the tempo asked for before it', () async {
    rig.engine.lags = true;
    await rig.tap(PedalButton.track4);
    await rig.tap(PedalButton.track1);
    await rig.tap(PedalButton.undo);
    expect(rig.engine.tempos, [50, 99]);
    await rig.hold(PedalButton.clear);
    rig.engine.tempo(100);
    await rig.settle();
    await rig.tap(PedalButton.clear);
    expect(rig.engine.tempos, [50, 99, 101]);
  });

  test('a failed change is refused as a tempo change, not a clear', () async {
    rig.engine.setTempoResult = le.EngineResult.invalid;
    await rig.tap(PedalButton.undo);
    expect(rig.control.state.footTempoRefusal, FootTempoRefusal.failed);
    expect(rig.control.state.footTempoRefusedClear, isFalse);
  });

  test('a refused tap is left to the looper to say', () async {
    final refused = <EngineResult>[];
    final sub = rig.looper.tapTempoRefusals.listen(refused.add);
    addTearDown(sub.cancel);
    rig.engine.tapTempoResult = le.EngineResult.externalClock;
    await rig.tap(PedalButton.track1);
    expect(refused, [EngineResult.externalClock]);
    expect(rig.control.state.footTempoFailure, 0);
  });

  test('a step from no tempo starts at 120', () async {
    rig.engine.tempo(0);
    await rig.settle();
    await rig.tap(PedalButton.clear);
    expect(rig.engine.tempos, [121]);
  });

  test('holding Clear clears the tempo, saves it and does not step', () async {
    await rig.hold(PedalButton.clear);
    expect(rig.engine.clears, 1);
    expect(rig.engine.tempos, isEmpty);
    expect(rig.engine.clearCalls, 0, reason: 'no loop is cleared');
    expect(await rig.settings.loadTempoBpm(), 0);
    expect(rig.control.state.footTempoFailure, 0);
  });

  test('a tempo the engine keeps is refused with its reason', () async {
    rig.engine
      ..follow(le.TempoFollowState.retimes)
      ..clearResult = le.EngineResult.notReady;
    await rig.poll();
    await rig.hold(PedalButton.clear);
    expect(rig.engine.clears, 1);
    expect(rig.control.state.footTempoFailure, 1);
    expect(rig.control.state.footTempoRefusal, FootTempoRefusal.held);
    expect(rig.control.state.footTempoRefusedClear, isTrue);
    // The loops follow a new tempo, so the rest works.
    await rig.tap(PedalButton.undo);
    expect(rig.engine.tempos, [99]);
  });

  test('with no tempo there is nothing to clear, halve or double', () async {
    rig.engine.tempo(0);
    await rig.settle();
    await rig.hold(PedalButton.clear);
    await rig.tap(PedalButton.track4);
    await rig.hold(PedalButton.track4);
    expect(rig.engine.clears, 0);
    expect(rig.engine.tempos, isEmpty);
    expect(rig.control.state.footTempoFailure, 0);
  });

  test('Track 1 taps on contact, once per stomp', () async {
    await rig.down(PedalButton.track1);
    expect(rig.engine.tapTempoCallCount, 1);
    await rig.up(PedalButton.track1);
    expect(rig.engine.tapTempoCallCount, 1);
  });

  test('Track 2 steps through the click choices and around', () async {
    final start = rig.looper.state.transport.clickMode;
    rig.engine.clickModeRequests.clear();
    for (var i = 0; i < 4; i++) {
      await rig.tap(PedalButton.track2);
    }
    expect(rig.engine.clickModeRequests.toSet(), hasLength(4));
    expect(rig.looper.state.transport.clickMode, start);
  });

  test('Track 3 steps through the count-in lengths and around', () async {
    final start = rig.looper.state.transport.countInBars;
    rig.engine.recordStartRequests.clear();
    for (var i = 0; i < 4; i++) {
      await rig.tap(PedalButton.track3);
    }
    final asked = [
      for (final request in rig.engine.recordStartRequests) request.countInBars,
    ];
    const order = [0, 1, 2, 4];
    final from = order.indexOf(start);
    expect(asked, [for (var i = 1; i <= 4; i++) order[(from + i) % 4]]);
  });

  test('quick presses on the click and the count-in each step on', () async {
    // The first press on each: from here every write is one step further.
    TransportState transport() => rig.looper.state.transport;
    final click = kHearClickChoices.indexOf(transport().clickMode);
    final count = kCountInBarOptions.indexOf(transport().countInBars);
    for (final button in [PedalButton.track2, PedalButton.track3]) {
      for (var press = 0; press < 3; press++) {
        rig.link
          ..press(button, down: true)
          ..press(button, down: false);
      }
      await rig.settle();
    }
    expect(transport().clickMode, kHearClickChoices[(click + 3) % 4]);
    expect(transport().countInBars, kCountInBarOptions[(count + 3) % 4]);
    // The next press goes on from there.
    await rig.tap(PedalButton.track2);
    expect(transport().clickMode, kHearClickChoices[click]);
  });

  test('a tempo too slow for the loops is refused and not saved', () async {
    rig.engine
      ..follow(le.TempoFollowState.retimes)
      ..slowest = 100;
    await rig.poll();
    await rig.tap(PedalButton.clear);
    expect(rig.engine.tempos, [101]);
    for (final button in [PedalButton.track4, PedalButton.undo]) {
      rig.engine.slowest = 101;
      final failures = rig.control.state.footTempoFailure;
      await rig.tap(button);
      expect(rig.control.state.footTempoFailure, failures + 1);
      expect(rig.control.state.footTempoRefusal, FootTempoRefusal.tooSlow);
    }
    expect(rig.engine.tempos, [101]);
    expect(rig.tempo.state.bpm, 101);
    expect(await rig.settings.loadTempoBpm(), 101);
    // The refused step does not count: the next one steps from 101.
    await rig.tap(PedalButton.clear);
    expect(rig.engine.tempos, [101, 102]);
  });

  test('stopped, the tempo pedals say so and the click still steps', () async {
    rig.looper.stopEngine();
    rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
      isRunning: false,
    );
    await rig.settle();
    var failures = 0;
    for (final (stomp, clear) in [
      (() => rig.tap(PedalButton.track1), false),
      (() => rig.tap(PedalButton.undo), false),
      (() => rig.tap(PedalButton.clear), false),
      (() => rig.hold(PedalButton.clear), true),
      (() => rig.tap(PedalButton.track4), false),
    ]) {
      await stomp();
      expect(rig.control.state.footTempoFailure, ++failures);
      expect(rig.control.state.footTempoRefusal, FootTempoRefusal.stopped);
      expect(rig.control.state.footTempoRefusedClear, clear);
    }
    expect(rig.engine.tempos, isEmpty);
    expect(rig.engine.tapTempoCallCount, 0);
    expect(rig.link.lastFrame!.isOn(PedalButton.track1), isFalse);
    final click = rig.looper.state.transport.clickMode;
    await rig.tap(PedalButton.track2);
    expect(rig.looper.state.transport.clickMode, isNot(click));
    expect(rig.control.state.footTempoFailure, failures);
  });

  test('Track 4 halves on release and doubles on hold, in range', () async {
    await rig.down(PedalButton.track4);
    expect(rig.engine.tempos, isEmpty);
    await rig.up(PedalButton.track4);
    await rig.settle();
    expect(rig.engine.tempos, [50]);
    // 25 is under the range.
    await rig.tap(PedalButton.track4);
    expect(rig.engine.tempos, [50]);
    await rig.hold(PedalButton.track4);
    await rig.hold(PedalButton.track4);
    await rig.hold(PedalButton.track4);
    // 400 is over it.
    expect(rig.engine.tempos, [50, 100, 200]);
    expect(rig.control.state.footTempoFailure, 0);
  });

  test('the steps stop at 30 and 300 and say nothing', () async {
    rig.engine.tempo(30);
    await rig.settle();
    await rig.tap(PedalButton.undo);
    rig.engine.tempo(300);
    await rig.settle();
    await rig.tap(PedalButton.clear);
    expect(rig.engine.tempos, isEmpty);
    expect(rig.control.state.footTempoFailure, 0);
  });

  for (final (follow, refusal) in [
    (le.TempoFollowState.noGrid, FootTempoRefusal.noGrid),
    (le.TempoFollowState.noFollower, FootTempoRefusal.noFollower),
    (le.TempoFollowState.busy, FootTempoRefusal.busy),
  ]) {
    test('a locked tempo (${follow.name}) refuses every tempo pedal with '
        'why', () async {
      rig.engine.follow(follow);
      await rig.poll();
      var failures = 0;
      Future<void> refused(Future<void> stomp, {bool clear = false}) async {
        await stomp;
        expect(rig.control.state.footTempoFailure, ++failures);
        expect(rig.control.state.footTempoRefusal, refusal);
        expect(rig.control.state.footTempoRefusedClear, clear);
      }

      await refused(rig.tap(PedalButton.undo));
      await refused(rig.tap(PedalButton.clear));
      await refused(rig.hold(PedalButton.clear), clear: true);
      await refused(rig.tap(PedalButton.track1));
      await refused(rig.tap(PedalButton.track4));
      await refused(rig.hold(PedalButton.track4));
      expect(rig.engine.tempos, isEmpty);
      expect(rig.engine.clears, 0);
      expect(rig.engine.tapTempoCallCount, 0);
      expect(await rig.settings.loadTempoBpm(), isNot(99));
    });
  }

  test('a tempo a MIDI clock sets refuses the pedals', () async {
    rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
      tempoSource: le.TempoSource.external,
    );
    await rig.poll();
    await rig.tap(PedalButton.track1);
    expect(rig.control.state.footTempoRefusal, FootTempoRefusal.clock);
    expect(rig.control.state.footTempoFailure, 1);
    expect(rig.engine.tapTempoCallCount, 0);
    // The click is still the player's.
    rig.engine.clickModeRequests.clear();
    await rig.tap(PedalButton.track2);
    expect(rig.engine.clickModeRequests, hasLength(1));
  });

  test('a running take holds the click and the count-in', () async {
    rig.engine.recording();
    await rig.poll();
    rig.engine.clickModeRequests.clear();
    rig.engine.recordStartRequests.clear();
    await rig.tap(PedalButton.track2);
    expect(rig.control.state.footTempoRefusal, FootTempoRefusal.clickLocked);
    await rig.tap(PedalButton.track3);
    expect(rig.control.state.footTempoRefusal, FootTempoRefusal.countInLocked);
    expect(rig.control.state.footTempoFailure, 2);
    expect(rig.engine.clickModeRequests, isEmpty);
    expect(rig.engine.recordStartRequests, isEmpty);
  });

  test('Bank does nothing, and Exit keeps the tempo', () async {
    await rig.tap(PedalButton.bank);
    expect(rig.control.state.activeBank, 0);
    expect(rig.control.state.mode, InteractionMode.tempo);
    await rig.tap(PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.record);
    expect(rig.engine.tempos, isEmpty);
  });

  test('nothing changes while the power-off dialog is up', () async {
    rig.powerOffUp = true;
    for (final button in [
      PedalButton.undo,
      PedalButton.clear,
      PedalButton.track1,
      PedalButton.track4,
    ]) {
      await rig.tap(button);
      rig.control.activateFootTempoPedal(button);
    }
    rig.control.activateFootTempoPedal(PedalButton.clear, hold: true);
    await rig.settle();
    expect(rig.engine.tempos, isEmpty);
    expect(rig.engine.clears, 0);
    expect(rig.engine.tapTempoCallCount, 0);
  });

  test('a touch and a screen reader reach the same pedals', () async {
    final contact = Object();
    rig.control.footTempoPressed(PedalButton.undo, contact);
    rig.control.footTempoReleased(PedalButton.undo, contact);
    await rig.settle();
    rig.control.activateFootTempoPedal(PedalButton.track4, hold: true);
    await rig.settle();
    rig.control.activateFootTempoPedal(PedalButton.clear, hold: true);
    await rig.settle();
    expect(rig.engine.tempos, [99, 198]);
    expect(rig.engine.clears, 1);
  });

  test('the click and the count-in pedals are lit while on', () async {
    bool lit(PedalButton button) => rig.link.lastFrame!.isOn(button);
    Future<void> until(PedalButton button, bool Function() reached) async {
      for (var i = 0; i < 4 && !reached(); i++) {
        await rig.tap(button);
      }
      expect(reached(), isTrue);
    }

    TransportState transport() => rig.looper.state.transport;
    await until(
      PedalButton.track2,
      () => transport().clickMode == ClickMode.off,
    );
    await until(PedalButton.track3, () => transport().countInBars == 0);
    expect(lit(PedalButton.track2), isFalse);
    expect(lit(PedalButton.track3), isFalse);
    await rig.tap(PedalButton.track2);
    expect(lit(PedalButton.track2), isTrue);
    expect(lit(PedalButton.track3), isFalse);
    await rig.tap(PedalButton.track3);
    expect(lit(PedalButton.track3), isTrue);
    expect(lit(PedalButton.track1), isTrue, reason: 'Tap');
  });

  test('the default Custom opens it, and Exit goes back there', () async {
    rig.control
      ..setMode(InteractionMode.record)
      ..setMode(InteractionMode.custom)
      ..toggleBank();
    await rig.tap(PedalButton.track3);
    expect(rig.control.state.mode, InteractionMode.tempo);
    await rig.tap(PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.custom);
  });

  test('a saved Custom setup keeps its Tap tempo', () {
    final saved = PedalSetup.fresh.withCustom(
      PedalButton.track3,
      bank: 1,
      pair: const ControlGesturePair(
        press: CommandAction(ControlCommand.tapTempo),
      ),
    );
    expect(
      PedalSetup.decode(saved.encode()).customFor(PedalButton.track3, bank: 1),
      saved.customFor(PedalButton.track3, bank: 1),
    );
    expect(
      ControlAction.tryParse('mode:tempo'),
      const ModeAction(InteractionMode.tempo),
    );
  });
}
