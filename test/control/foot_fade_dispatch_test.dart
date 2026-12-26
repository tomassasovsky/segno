import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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
import 'package:segno/control/model/foot_fade.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, RequestAdmission, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

/// Accepts every fade and records exactly what Control asked for.
class _Engine extends FakeAudioEngine {
  final toggles = <(int, double)>[];
  final _results = <int, le.EngineResult>{};
  var _request = 0;
  bool refuse = false;

  @override
  RequestAdmission toggleFade({required int channel, required double seconds}) {
    if (refuse) return (result: le.EngineResult.invalid, request: 0);
    toggles.add((channel, seconds));
    final request = ++_request;
    _results[request] = le.EngineResult.ok;
    return (result: le.EngineResult.ok, request: request);
  }

  /// The end each track was told to fade to: true for full level.
  final ends = <int, bool>{};

  @override
  RequestAdmission fadeTo({
    required int channel,
    required bool fadeIn,
    required double seconds,
  }) {
    if (refuse) return (result: le.EngineResult.invalid, request: 0);
    ends[channel] = fadeIn;
    toggles.add((channel, seconds));
    final request = ++_request;
    _results[request] = le.EngineResult.ok;
    return (result: le.EngineResult.ok, request: request);
  }

  @override
  le.EngineResult? readRequestResult(int request) =>
      _results.remove(request) ?? super.readRequestResult(request);
}

/// A repository whose session the test can replace.
class _Looper extends LooperRepository {
  new({required super.engine, super.ticker});

  int? revision;

  @override
  int get sessionRevision => revision ?? super.sessionRevision;
}

const _holdThreshold = Duration(milliseconds: 820);

TrackSnapshot _recorded({
  le.FadeImage fade = const le.FadeImage(),
  int lengthFrames = 48000,
}) => TrackSnapshot(
  state: le.TrackState.playing,
  volume: 1,
  muted: false,
  lengthFrames: lengthFrames,
  undoDepth: 0,
  rms: 0,
  peak: 0,
  fade: fade,
);

/// Publishes recorded tracks [recorded], with [faded] ones at zero.
void _publish(
  _Engine engine, {
  required Set<int> recorded,
  Set<int> faded = const {},
}) => engine.nextSnapshot = engine.nextSnapshot.copyWith(
  tracks: [
    for (var channel = 0; channel < 8; channel++)
      if (recorded.contains(channel))
        _recorded(
          fade: faded.contains(channel)
              ? const le.FadeImage(amount: 0, target: 0)
              : const le.FadeImage(),
        )
      else
        const TrackSnapshot.empty(),
  ],
);

class _Rig {
  new({Set<int> recorded = const {0, 1, 4}}) {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      sampleRate: 48000,
      tracks: [
        for (var channel = 0; channel < 8; channel++)
          if (recorded.contains(channel))
            const TrackSnapshot(
              state: le.TrackState.playing,
              volume: 1,
              muted: false,
              lengthFrames: 48000,
              undoDepth: 0,
              rms: 0,
              peak: 0,
            )
          else
            const TrackSnapshot.empty(),
      ],
    );
    looper = _Looper(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    settings = SettingsRepository(store: store);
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
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
      ),
      tunerSettings: TunerSettings(settings: settings),
    );
    link.hello();
  }

  final engine = _Engine();
  final store = FakeKeyValueStore();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  late final _Looper looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final ControlCubit control;

  final _contacts = <PedalButton, Object>{};
  void press(PedalButton button) {
    final contact = Object();
    _contacts[button] = contact;
    control.footFadePressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footFadeReleased(button, contact);
  }

  /// The stored record, decoded independently of FadeSettings.
  Future<FadeDurations?> stored() async {
    final record = await settings.readFadeDurationsCheckpoint();
    return record == null ? null : FadeDurations.fromJson(jsonDecode(record));
  }

  Future<void> close() async {
    await control.close();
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
  Future<_Rig> enter({
    Set<int> recorded = const {0, 1, 4},
    FadeUnit unit = FadeUnit.seconds,
  }) async {
    final rig = _Rig(recorded: recorded);
    await rig.fade.load();
    await rig.fade.setUnit(unit);
    rig.control.setMode(InteractionMode.fade);
    await _pump();
    return rig;
  }

  Future<void> tap(_Rig rig, PedalButton button) async {
    rig.press(button);
    await _pump(const Duration(milliseconds: 50));
    rig.release(button);
    await _pump();
  }

  Future<void> hold(_Rig rig, PedalButton button) async {
    rig.press(button);
    await _pump(_holdThreshold);
    rig.release(button);
    await _pump();
  }

  test('Undo and Clear glow once the Fade times can be used', () async {
    final rig = _Rig();
    try {
      rig.control.setMode(InteractionMode.fade);
      await _pump();
      expect(rig.link.lastFrame!.isLit(PedalButton.undo), isFalse);
      expect(rig.link.lastFrame!.isLit(PedalButton.clear), isFalse);
      await rig.fade.load();
      await _pump();
      expect(rig.link.lastFrame!.isDim(PedalButton.undo), isTrue);
      expect(rig.link.lastFrame!.isDim(PedalButton.clear), isTrue);
    } finally {
      await rig.close();
    }
  });

  test('entry selects the shared Default', () async {
    final rig = await enter();
    try {
      expect(rig.control.state.mode, InteractionMode.fade);
      expect(rig.control.state.footFade, const FootFadeSelection());
    } finally {
      await rig.close();
    }
  });

  test('a track tap fades on release at the effective duration', () async {
    final rig = await enter();
    try {
      rig.press(PedalButton.track1);
      await _pump(const Duration(milliseconds: 50));
      expect(rig.engine.toggles, isEmpty, reason: 'nothing at contact');
      rig.release(PedalButton.track1);
      await _pump();
      expect(rig.engine.toggles, [(0, 4.0)]);
    } finally {
      await rig.close();
    }
  });

  test('a track hold selects its time and never fades', () async {
    final rig = await enter();
    try {
      await hold(rig, PedalButton.track2);
      expect(rig.engine.toggles, isEmpty);
      expect(
        rig.control.state.footFade,
        const FootFadeSelection(timeChannel: 1),
      );
    } finally {
      await rig.close();
    }
  });

  test('a pending track hold follows a bank change until it fires', () async {
    final rig = await enter();
    try {
      rig.press(PedalButton.track1);
      await _pump(const Duration(milliseconds: 100));
      await tap(rig, PedalButton.bank);
      expect(rig.control.state.activeBank, 1);
      await _pump(_holdThreshold);
      rig.release(PedalButton.track1);
      await _pump();
      // Slot 0 of bank B is track 5 (channel 4), resolved at activation.
      expect(
        rig.control.state.footFade,
        const FootFadeSelection(timeChannel: 4),
      );
      expect(rig.engine.toggles, isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('editing an inherited track time creates its override only', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.undo); // Default 4.0 -> 3.5
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 3500),
      );
      await hold(rig, PedalButton.track1); // select track 1's time
      await tap(rig, PedalButton.clear); // inherited 3.5 -> override 4.0
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(
          unit: FadeUnit.seconds,
          defaultMs: 3500,
          overrides: const {0: 4000},
        ),
      );
      await tap(rig, PedalButton.track1);
      expect(rig.engine.toggles.last, (0, 4.0));
      await tap(rig, PedalButton.track2);
      expect(rig.engine.toggles.last, (1, 3.5));
    } finally {
      await rig.close();
    }
  });

  // Each test stays well under the fake link's status timeout, which
  // legitimately cancels open gestures.
  test('holding Undo makes a track inherit Default again', () async {
    final rig = await enter();
    try {
      await hold(rig, PedalButton.track1);
      await tap(rig, PedalButton.clear);
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, overrides: const {0: 4500}),
      );
      await hold(rig, PedalButton.undo);
      await _pump();
      expect(await rig.stored(), FadeDurations(unit: FadeUnit.seconds));
      expect(
        rig.control.state.footFade,
        const FootFadeSelection(timeChannel: 0),
      );
    } finally {
      await rig.close();
    }
  });

  test('holding Bank selects Default and holding Undo resets it', () async {
    final rig = await enter();
    try {
      await hold(rig, PedalButton.track1);
      await hold(rig, PedalButton.bank);
      expect(rig.control.state.footFade, const FootFadeSelection());
      await rig.fade.setDefault(6000);
      await hold(rig, PedalButton.undo);
      await _pump();
      expect(await rig.stored(), FadeDurations(unit: FadeUnit.seconds));
    } finally {
      await rig.close();
    }
  });

  test('rapid steps queued behind a pending write each count', () async {
    final rig = await enter();
    try {
      await Future.wait([
        rig.control.stepFootFadeTime(1),
        rig.control.stepFootFadeTime(1),
      ]);
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 5000),
      );
    } finally {
      await rig.close();
    }
  });

  test('an encoder detent is one step of the selected time, and leaves the '
      'master volume (SEG-170)', () async {
    final rig = await enter();
    try {
      rig.control.encoderTurned(1);
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 4500),
      );
      rig.control.encoderTurned(-3);
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 3000),
      );
      // A selected track's own time, and Default stays.
      await hold(rig, PedalButton.track1);
      rig.control.encoderTurned(2);
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(
          unit: FadeUnit.seconds,
          defaultMs: 3000,
          overrides: const {0: 4000},
        ),
      );
      expect(rig.link.lastFrame!.masterGain, 1);
      expect(rig.engine.toggles, isEmpty);
      // Out of Fade it is the volume again, and the times stay.
      rig.control
        ..setMode(InteractionMode.record)
        ..encoderTurned(-16);
      await _pump();
      expect(rig.link.lastFrame!.masterGain, closeTo(0.75, 1e-6));
      expect((await rig.stored())!.valueOf(0), 4000);
    } finally {
      await rig.close();
    }
  });

  test('encoder detents that wait together are written together, each time on '
      'its own (SEG-170)', () async {
    final rig = await enter();
    try {
      final written = <FadeDurations>[];
      final edits = rig.fade.ordinaryChanges.listen(
        (change) => written.add(change.durations),
      );
      for (var i = 0; i < 6; i++) {
        rig.control.encoderTurned(1);
      }
      // Another time, selected meanwhile, takes the detents after it.
      rig.control.selectFootFadeTrackTime(0);
      for (var i = 0; i < 4; i++) {
        rig.control.encoderTurned(-1);
      }
      await _pump();
      expect(written, [
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 7000),
        FadeDurations(
          unit: FadeUnit.seconds,
          defaultMs: 7000,
          overrides: const {0: 5000},
        ),
      ]);
      expect(await rig.stored(), written.last);
      await edits.cancel();
    } finally {
      await rig.close();
    }
  });

  test('a turn, a reset and pedal steps apply in the order they were made '
      '(SEG-170)', () async {
    final rig = await enter();
    try {
      rig.control.encoderTurned(1);
      await Future<void>.value();
      rig.control.encoderTurned(5);
      unawaited(rig.control.resetFootFadeTime());
      await _pump();
      expect(rig.fade.live.defaultMs, 4000);

      rig.control.encoderTurned(-20); // stops at the shortest
      unawaited(rig.control.stepFootFadeTime(1));
      await _pump();
      expect(rig.fade.live.defaultMs, 1000);
    } finally {
      await rig.close();
    }
  });

  test('a turn made before a session loads never changes that session '
      '(SEG-170)', () async {
    final rig = await enter();
    try {
      final loaded = Completer<void>();
      final load = rig.fade.owner.runExclusive(() async {
        await loaded.future;
        rig.looper.revision = rig.looper.sessionRevision + 1;
        await rig.fade.installSession(FadeDurations(defaultMs: 9000));
      });
      await _pump();
      rig.control
        ..encoderTurned(1)
        ..encoderTurned(5);
      loaded.complete();
      await load;
      await _pump();
      expect(rig.fade.live.defaultMs, 9000);
      expect((await rig.stored())!.defaultMs, 9000);
    } finally {
      await rig.close();
    }
  });

  test('turns, resets, unit changes, pedal steps and session loads in any '
      'order end as if each had been done in turn (SEG-170)', () async {
    for (var seed = 0; seed < 60; seed++) {
      final random = Random(seed);
      final rig = await enter();
      try {
        // Every edit in the order it was made, with the session it was made
        // in; a load has none.
        final made =
            <({int? session, FadeDurations Function(FadeDurations) run})>[];
        void edit(FadeDurations Function(FadeDurations) run) =>
            made.add((session: rig.looper.sessionRevision, run: run));
        FadeDurations Function(FadeDurations) stepped(
          int? channel,
          int steps,
        ) =>
            (times) => times.withValue(
              channel,
              times.unit.at(
                (times.stepOf(channel) + steps).clamp(0, times.unit.steps - 1),
              ),
            );

        var session = rig.looper.sessionRevision;
        var times = rig.fade.live;
        for (var i = 0; i < 40; i++) {
          final channel = rig.control.state.footFade.timeChannel;
          switch (random.nextInt(8)) {
            case 0 || 1 || 2:
              final detents = random.nextInt(13) - 6;
              if (detents == 0) continue;
              edit(stepped(channel, detents));
              rig.control.encoderTurned(detents);
            case 3:
              final step = random.nextBool() ? 1 : -1;
              edit(stepped(channel, step));
              unawaited(rig.control.stepFootFadeTime(step));
            case 4:
              edit(
                (times) => times.withValue(
                  channel,
                  channel == null ? times.unit.initial : null,
                ),
              );
              unawaited(rig.control.resetFootFadeTime());
            case 5:
              final unit = rig.fade.live.unit.other;
              edit((times) => times.withUnit(unit));
              unawaited(rig.control.switchFootFadeUnit());
            case 6:
              if (random.nextBool()) {
                rig.control.selectFootFadeDefault();
              } else {
                rig.control.selectFootFadeTrackTime(random.nextInt(2));
              }
            case 7:
              final incoming = FadeDurations(
                defaultMs: 500 * (1 + random.nextInt(60)),
                overrides: {1: 500 * (1 + random.nextInt(60))},
              );
              made.add((
                session: null,
                run: (times) => incoming.withUnit(times.unit),
              ));
              unawaited(
                rig.fade.owner.runExclusive(() async {
                  rig.looper.revision = rig.looper.sessionRevision + 1;
                  await rig.fade.installSession(incoming);
                }),
              );
          }
          // Sometimes nothing, a part or all of what waits is written.
          for (var turns = random.nextInt(12); turns > 6; turns--) {
            await Future<void>.value();
          }
          if (random.nextInt(8) == 0) await _pump();
        }
        await _pump();
        await rig.fade.owner.flush();
        await _pump();

        for (final change in made) {
          if (change.session == null) session++;
          // An edit made in a session that is gone changes nothing.
          if (change.session case final made? when made != session) continue;
          times = change.run(times);
        }
        expect(rig.fade.live, times, reason: 'seed $seed');
        expect(await rig.stored(), times, reason: 'seed $seed');
      } finally {
        await rig.close();
      }
    }
  });

  test('in Loops an encoder detent steps the passes (SEG-170)', () async {
    final rig = await enter(unit: FadeUnit.loops);
    try {
      rig.control.encoderTurned(-1);
      await _pump();
      expect(await rig.stored(), FadeDurations(defaultPasses: 0.5));
      rig.control.encoderTurned(-20); // stops at the shortest
      await _pump();
      expect((await rig.stored())!.valueOf(null), FadeUnit.loops.at(0));
    } finally {
      await rig.close();
    }
  });

  test('in Loops the pedals step the passes, and a fade lasts them', () async {
    final rig = await enter(unit: FadeUnit.loops);
    try {
      await tap(rig, PedalButton.track1); // one second long
      expect(rig.engine.toggles.last, (0, 1.0));
      await tap(rig, PedalButton.undo);
      await tap(rig, PedalButton.track1);
      expect(rig.engine.toggles.last, (0, 0.5));
      await hold(rig, PedalButton.undo);
      await _pump();
      expect((await rig.stored())!.valueOf(null), 1);
    } finally {
      await rig.close();
    }
  });

  test('holding Clear switches between Loops and Seconds, and each keeps its '
      'times', () async {
    final rig = await enter(unit: FadeUnit.loops);
    try {
      await tap(rig, PedalButton.undo); // half a pass
      await hold(rig, PedalButton.track1);
      await hold(rig, PedalButton.clear);
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, defaultPasses: 0.5),
        reason: 'and the hold does not lengthen the time',
      );
      expect(
        rig.control.state.footFade,
        const FootFadeSelection(timeChannel: 0),
      );
      await tap(rig, PedalButton.track1);
      expect(rig.engine.toggles.last, (0, 4.0));
      await hold(rig, PedalButton.clear);
      await _pump();
      expect(await rig.stored(), FadeDurations(defaultPasses: 0.5));
    } finally {
      await rig.close();
    }
  });

  test(
    'holding Clear does nothing while the saved times cannot be used',
    () async {
      final rig = _Rig();
      try {
        rig.control.setMode(InteractionMode.fade);
        await _pump();
        await hold(rig, PedalButton.clear);
        expect(await rig.stored(), isNull);
      } finally {
        await rig.close();
      }
    },
  );

  test('Fade mode lights faded track switches only', () async {
    final rig = await enter();
    try {
      _publish(rig.engine, recorded: {0, 1, 4}, faded: {1});
      rig.ticks.add(null);
      await _pump();
      final mask = rig.link.lastFrame!.onMask;
      expect(mask & (1 << PedalButton.track2.index), isNonZero);
      expect(mask & (1 << PedalButton.track1.index), 0);
    } finally {
      await rig.close();
    }
  });

  test('an edge step changes nothing', () async {
    final rig = await enter();
    try {
      await rig.fade.setDefault(500);
      await tap(rig, PedalButton.undo);
      await _pump();
      expect(
        await rig.stored(),
        FadeDurations(unit: FadeUnit.seconds, defaultMs: 500),
      );
    } finally {
      await rig.close();
    }
  });

  test('an empty track is unavailable, not a failure', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track3); // channel 2 is empty
      expect(rig.engine.toggles, isEmpty);
      expect(rig.control.state.footFadeFailure, 0);
    } finally {
      await rig.close();
    }
  });

  test('an engine refusal is reported once', () async {
    final rig = await enter();
    try {
      rig.engine.refuse = true;
      await tap(rig, PedalButton.track1);
      await _pump();
      expect(rig.control.state.footFadeFailure, 1);
    } finally {
      await rig.close();
    }
  });

  test('physical Mode exits with fades left running', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track1);
      rig.link.press(PedalButton.mode, down: true);
      await _pump();
      rig.link.press(PedalButton.mode, down: false);
      await _pump();
      expect(rig.control.state.mode, InteractionMode.record);
      expect(rig.engine.toggles, [(0, 4.0)], reason: 'Exit adds no toggle');
    } finally {
      await rig.close();
    }
  });

  test('an assigned Fade that reaches no track says so, outside the Fade '
      'surface', () async {
    final rig = _Rig();
    try {
      await rig.fade.load();
      await rig.control.setPedalSetup(
        const PedalSetup()
            .withCustom(
              PedalButton.clear,
              bank: 0,
              pair: const ControlGesturePair(
                press: TrackOperationAction(
                  operation: TrackOperation.fade,
                  scope: FixedTrackScope(2),
                ),
              ),
            )
            .withCustom(
              PedalButton.undo,
              bank: 0,
              pair: const ControlGesturePair(
                press: TrackOperationAction(
                  operation: TrackOperation.fade,
                  scope: FixedTrackScope(4),
                ),
              ),
            ),
      );
      rig.control.setMode(InteractionMode.custom);
      Future<void> stomp(PedalButton button) async {
        rig.link.press(button, down: true);
        await _pump(const Duration(milliseconds: 50));
        rig.link.press(button, down: false);
        await _pump();
      }

      // Track 3 is empty: nothing fades, and the stomp names the empty
      // track rather than offering a retry.
      await stomp(PedalButton.clear);
      expect(rig.engine.toggles, isEmpty);
      expect(rig.control.state.footFadeFailure, 1);
      expect(rig.control.state.footFadeRefusedEmpty, 1);
      // An engine refusal on a recorded track says so too, with the retry;
      // an accepted fade does not.
      rig.engine.refuse = true;
      await stomp(PedalButton.undo);
      expect(rig.control.state.footFadeFailure, 2);
      expect(rig.control.state.footFadeRefusedEmpty, 0);
      rig.engine.refuse = false;
      await stomp(PedalButton.undo);
      expect(rig.engine.toggles.map((toggle) => toggle.$1), [4]);
      expect(rig.control.state.footFadeFailure, 2);
      expect(rig.control.state.mode, InteractionMode.custom);
    } finally {
      await rig.close();
    }
  });

  test('an assigned all-tracks Fade toggles every recorded track', () async {
    final rig = _Rig();
    try {
      await rig.fade.load();
      rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
        tracks: [
          for (final (channel, track) in rig.engine.nextSnapshot.tracks.indexed)
            if (channel == 1) _recorded(lengthFrames: 96000) else track,
        ],
      );
      await rig.control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.clear,
          bank: 0,
          pair: const ControlGesturePair(
            press: TrackOperationAction(
              operation: TrackOperation.fade,
              scope: AllTracksScope(),
            ),
          ),
        ),
      );
      rig.control.setMode(InteractionMode.custom);
      rig.link.press(PedalButton.clear, down: true);
      await _pump(const Duration(milliseconds: 50));
      rig.link.press(PedalButton.clear, down: false);
      await _pump();
      // Each over a pass of its own loop.
      expect(rig.engine.toggles.toSet(), {(0, 1.0), (1, 2.0), (4, 1.0)});
      // The assignment reports active once every RECORDED track is faded;
      // empty tracks 2, 3, 5, 6 and 7 cannot fade and must not block it.
      _publish(rig.engine, recorded: {0, 1, 4}, faded: {0, 1, 4});
      rig.ticks.add(null);
      await _pump();
      expect(
        rig.link.lastFrame!.onMask & (1 << PedalButton.clear.index),
        isNonZero,
      );
    } finally {
      await rig.close();
    }
  });

  group('an assigned all-tracks Fade moves the tracks together (SEG-155)', () {
    /// Stomps All tracks · Fade over [fades], one per recorded track, and
    /// returns the end each was told to fade to.
    Future<Map<int, bool>> stomped(
      Map<int, le.FadeImage> fades, {
      Set<int> muted = const {},
      Set<int> stopped = const {},
      Set<int> firstTake = const {},
    }) async {
      final rig = _Rig(recorded: fades.keys.toSet());
      try {
        await rig.fade.load();
        rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
          tracks: [
            for (var channel = 0; channel < 8; channel++)
              if (fades[channel] case final fade?)
                TrackSnapshot(
                  state: firstTake.contains(channel)
                      ? le.TrackState.recording
                      : stopped.contains(channel)
                      ? le.TrackState.stopped
                      : le.TrackState.playing,
                  volume: 1,
                  muted: muted.contains(channel),
                  lengthFrames: 48000,
                  undoDepth: 0,
                  rms: 0,
                  peak: 0,
                  fade: fade,
                )
              else
                const TrackSnapshot.empty(),
          ],
        );
        await rig.control.setPedalSetup(
          const PedalSetup().withCustom(
            PedalButton.clear,
            bank: 0,
            pair: const ControlGesturePair(
              press: TrackOperationAction(
                operation: TrackOperation.fade,
                scope: AllTracksScope(),
              ),
            ),
          ),
        );
        rig.control.setMode(InteractionMode.custom);
        rig.ticks.add(null);
        await _pump();
        rig.link.press(PedalButton.clear, down: true);
        await _pump(const Duration(milliseconds: 50));
        rig.link.press(PedalButton.clear, down: false);
        await _pump();
        expect(rig.control.state.footFadeFailure, 0);
        return rig.engine.ends;
      } finally {
        await rig.close();
      }
    }

    const up = le.FadeImage();
    const out = le.FadeImage(amount: 0, target: 0);
    const fadingIn = le.FadeImage(amount: 0.5);
    const fadingOut = le.FadeImage(amount: 0.5, target: 0);

    test('one up: all go out', () async {
      expect(await stomped({0: up, 1: out, 4: fadingOut}), {
        0: false,
        1: false,
        4: false,
      });
    });

    test('one fading in: all go out', () async {
      expect(await stomped({0: fadingIn, 1: out}), {0: false, 1: false});
    });

    test('all out or fading out: all fade in', () async {
      expect(await stomped({0: out, 1: fadingOut, 4: out}), {
        0: true,
        1: true,
        4: true,
      });
    });

    test('muted and stopped tracks fade and count as the others', () async {
      expect(await stomped({0: up, 1: up, 4: out}, muted: {0}, stopped: {1}), {
        0: false,
        1: false,
        4: false,
      });
      expect(await stomped({0: out, 1: out}, muted: {0}, stopped: {1}), {
        0: true,
        1: true,
      });
    });

    test('a track on its first take is left alone and does not count as '
        'up', () async {
      expect(await stomped({0: up, 1: out, 4: out}, firstTake: {0}), {
        1: true,
        4: true,
      });
    });
  });
}
