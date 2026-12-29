import 'dart:async';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/foot_transpose_actions.dart';
import 'package:segno/control/model/foot_transpose.dart';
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

/// Steps the pitches and publishes them like the callback does.
class _Engine extends FakeAudioEngine {
  new(this.recorded);

  final Set<int> recorded;
  final pitches = <int, int>{};
  bool bypassed = false;

  /// Recorded tracks writing an overdub pass.
  final overdubbing = <int>{};
  final steps = <(int, int)>[];
  final installs = <(int, int)>[];
  final bypasses = <bool>[];
  final records = <int>[];
  final _results = <int, le.EngineResult>{};
  var _request = 0;

  /// Tracks whose requests run but whose receipts come too late.
  final late = <int>{};

  /// Recorded tracks that are stopped.
  final stopped = <int>{};
  final plays = <int>[];

  /// While set, the callback has not run: requests wait for [answer].
  bool slow = false;
  final _waiting = <void Function()>[];

  /// Runs what [slow] held back, in order.
  void answer() {
    slow = false;
    for (final run in _waiting) {
      run();
    }
    _waiting.clear();
  }

  /// Tracks the callback refuses, published as free (a punch-out fading).
  final fading = <int>{};

  /// What the callback's receipt reports for an admitted change.
  le.EngineResult receipt = le.EngineResult.ok;

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    transposeBypass: bypassed,
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (recorded.contains(channel))
          TrackSnapshot(
            state: overdubbing.contains(channel)
                ? le.TrackState.overdubbing
                : stopped.contains(channel)
                ? le.TrackState.stopped
                : le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
            transpose: (
              stored: pitches[channel] ?? 0,
              effective: bypassed ? 0 : pitches[channel] ?? 0,
            ),
          )
        else
          const TrackSnapshot.empty(),
    ],
  );

  RequestAdmission _answer(
    void Function() apply, {
    int? channel,
    bool Function()? over,
  }) {
    final request = ++_request;
    void run() {
      final result = fading.contains(channel)
          ? le.EngineResult.invalid
          : (over?.call() ?? false)
          ? le.EngineResult.capacity
          : receipt;
      if (!late.contains(channel)) _results[request] = result;
      if (result.isOk) apply();
      publish();
    }

    slow ? _waiting.add(run) : run();
    return (result: le.EngineResult.ok, request: request);
  }

  @override
  RequestAdmission transposeStep({required int channel, required int delta}) {
    steps.add((channel, delta));
    return _answer(
      () => pitches.update(channel, (st) => st + delta, ifAbsent: () => delta),
      channel: channel,
      over: () => ((pitches[channel] ?? 0) + delta).abs() > 12,
    );
  }

  @override
  RequestAdmission installTranspose({
    required int channel,
    required int semitones,
  }) {
    installs.add((channel, semitones));
    return _answer(() => pitches[channel] = semitones, channel: channel);
  }

  @override
  RequestAdmission setTransposeBypass({required bool bypassed}) {
    bypasses.add(bypassed);
    return _answer(() => this.bypassed = bypassed);
  }

  @override
  le.EngineResult? readRequestResult(int request) =>
      _results.remove(request) ?? super.readRequestResult(request);

  @override
  le.EngineResult play({int channel = 0, bool aligned = false}) {
    plays.add(channel);
    return super.play(channel: channel, aligned: aligned);
  }

  /// A punch-in on a transposed track is refused, as the engine refuses it.
  @override
  le.EngineResult record({int channel = 0}) {
    records.add(channel);
    if (!bypassed && (pitches[channel] ?? 0) != 0) {
      return le.EngineResult.transformed;
    }
    return super.record(channel: channel);
  }
}

/// A repository whose Session revision a test can move mid-toggle, the way
/// a Session load does.
class _Looper extends LooperRepository {
  new({required super.engine, required super.ticker});

  int? revision;

  @override
  int get sessionRevision => revision ?? super.sessionRevision;
}

class _Midi extends MidiDeviceRepository {
  new(SettingsRepository settings)
    : super(
        captures: null,
        loadSavedDevice: settings.loadMidiDevice,
        saveSavedDevice: settings.saveMidiDevice,
        pollInterval: Duration.zero,
      );
  final inputs = StreamController<MidiInputMessage>.broadcast();
  MidiInputSession get session => const MidiInputSession('test-midi', 1);
  @override
  Map<String, MidiInputSession> get sessions => {session.device: session};
  @override
  Stream<MidiInputMessage> get messages => inputs.stream;
  void push(int id, int value) => inputs.add(
    MidiInputMessage(
      session,
      RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: id,
        value: value,
      ),
    ),
  );
  @override
  Future<void> dispose() async {
    await inputs.close();
    await super.dispose();
  }
}

class _Rig {
  new({Set<int> recorded = const {0, 1, 4}, ExternalJackSetup? jack})
    : engine = _Engine({...recorded}) {
    engine.publish();
    if (jack != null) {
      store.values['pedal.setup'] = const PedalSetup()
          .copyWith(
            external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: jack}),
          )
          .encode();
    }
    looper = _Looper(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    settings = SettingsRepository(store: store);
    mix = testMixSettings(looper, settings: settings);
    persistence = FxChainPersistence(looper: looper);
    pedal = PedalRepository(link);
    midi = _Midi(settings);
    controller = ControllerRepository(sources: [ConsoleCtrlSource(pedal)]);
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
      controller: controller,
      midiDevices: midi,
      takeLocked: () => powerOffUp,
      tunerSettings: TunerSettings(settings: settings),
    );
    link.hello();
  }

  final _Engine engine;
  final store = FakeKeyValueStore();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  late final _Looper looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final _Midi midi;
  late final ControllerRepository controller;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final ControlCubit control;

  /// The power-off route is up: takes and performance actions are locked.
  bool powerOffUp = false;

  final _contacts = <PedalButton, Object>{};
  void press(PedalButton button) {
    final contact = Object();
    _contacts[button] = contact;
    control.footTransposePressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footTransposeReleased(button, contact);
  }

  /// Lets the repository poll the published snapshot.
  Future<void> poll() async {
    ticks.add(null);
    await _pump();
  }

  Future<void> close() async {
    await control.close();
    await fade.close();
    await persistence.close();
    await mix.close();
    await controller.dispose();
    await midi.dispose();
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
    Map<int, int> pitches = const {},
  }) async {
    final rig = _Rig(recorded: recorded);
    rig.engine
      ..pitches.addAll(pitches)
      ..publish();
    await rig.poll();
    rig.control.setMode(InteractionMode.transpose);
    await _pump();
    return rig;
  }

  Future<void> tap(_Rig rig, PedalButton button) async {
    rig.press(button);
    await _pump(const Duration(milliseconds: 50));
    rig.release(button);
    await _pump(const Duration(milliseconds: 30));
    await rig.poll();
  }

  Future<void> hold(_Rig rig, PedalButton button) async {
    rig.press(button);
    await _pump(const Duration(milliseconds: 850));
    rig.release(button);
    await _pump(const Duration(milliseconds: 30));
    await rig.poll();
  }

  Set<int> selected(_Rig rig) => rig.control.state.footTranspose.channels;

  int stored(_Rig rig, int channel) =>
      rig.looper.state.tracks[channel].transpose.stored;

  test('the selected track enters selected, and an empty one does not '
      '(screens 01 and 03)', () async {
    var rig = await enter();
    try {
      expect(selected(rig), {0});
    } finally {
      await rig.close();
    }
    rig = await enter(recorded: const {1});
    try {
      expect(selected(rig), isEmpty);
      await tap(rig, PedalButton.undo);
      await hold(rig, PedalButton.clear);
      expect(rig.engine.steps, isEmpty);
      expect(rig.engine.installs, isEmpty);
      expect(rig.control.state.footTransposeFailure, 0);
    } finally {
      await rig.close();
    }
  });

  test('the track pedals select across banks and Undo and Clear step the '
      'selection (screen 02)', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track2);
      await tap(rig, PedalButton.bank);
      expect(rig.control.state.activeBank, 1);
      await tap(rig, PedalButton.track1);
      // An empty track does not join.
      await tap(rig, PedalButton.track4);
      expect(selected(rig), {0, 1, 4});
      await tap(rig, PedalButton.clear);
      expect(rig.engine.steps, [(0, 1), (1, 1), (4, 1)]);
      await tap(rig, PedalButton.track1);
      expect(selected(rig), {0, 1});
      await tap(rig, PedalButton.undo);
      await tap(rig, PedalButton.undo);
      expect(
        [
          for (final c in [0, 1, 4]) stored(rig, c),
        ],
        [-1, -1, 1],
      );
      expect(rig.engine.installs, isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('a held Undo or Clear resets the selection and takes no step', () async {
    final rig = await enter(pitches: {0: 2, 1: -3});
    try {
      await hold(rig, PedalButton.undo);
      expect(rig.engine.installs, [(0, 0)]);
      expect(rig.engine.steps, isEmpty);
      expect(stored(rig, 1), -3);
      await tap(rig, PedalButton.track2);
      await hold(rig, PedalButton.clear);
      expect(rig.engine.installs, [(0, 0), (1, 0)]);
      expect(rig.engine.steps, isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('one track at the limit holds the selection in that direction, and '
      'the pedal says so without a notice (screen 04)', () async {
    final rig = await enter(pitches: {0: 12, 1: -3});
    try {
      await tap(rig, PedalButton.track2);
      await tap(rig, PedalButton.clear);
      expect(rig.engine.steps, isEmpty);
      expect(rig.control.state.footTransposeFailure, 0);
      await tap(rig, PedalButton.undo);
      expect([stored(rig, 0), stored(rig, 1)], [11, -4]);
    } finally {
      await rig.close();
    }
  });

  test('a held Record / Play bypasses and restores, keeping pitches and '
      'selection; its tap records', () async {
    final rig = await enter(pitches: {0: 2});
    final refusals = <int>[];
    final subscription = rig.looper.transposeRecordRefusals.listen(
      refusals.add,
    );
    int mask() => rig.link.lastFrame!.onMask;
    try {
      expect(mask() & (1 << PedalButton.recPlay.index), isNonZero);
      // The transposed track refuses the overdub, with its notice.
      await tap(rig, PedalButton.recPlay);
      expect(rig.engine.records, [0]);
      expect(refusals, [0]);
      await hold(rig, PedalButton.recPlay);
      expect(rig.engine.bypasses, [true]);
      expect(rig.engine.records, [0]);
      expect(rig.looper.state.transposeBypass, isTrue);
      expect(stored(rig, 0), 2);
      expect(selected(rig), {0});
      expect(mask() & (1 << PedalButton.recPlay.index), 0);
      await tap(rig, PedalButton.recPlay);
      expect(refusals, [0]);
      await hold(rig, PedalButton.recPlay);
      expect(rig.engine.bypasses, [true, false]);
    } finally {
      await subscription.cancel();
      await rig.close();
    }
  });

  test('Record / Play resumes a stopped transposed track, which takes no '
      'overdub', () async {
    final rig = await enter(pitches: {0: 2});
    try {
      rig.engine
        ..stopped.add(0)
        ..publish();
      await rig.poll();
      await tap(rig, PedalButton.recPlay);
      expect(rig.engine.plays, [0]);
      // Bypassed, it takes one again.
      await hold(rig, PedalButton.recPlay);
      await tap(rig, PedalButton.recPlay);
      expect(rig.engine.plays, [0]);
    } finally {
      await rig.close();
    }
  });

  test('Arm overdub held on a stopped transposed track is refused', () async {
    final rig = await enter(pitches: {1: 2});
    final refused = <int>[];
    final subscription = rig.looper.transposeRecordRefusals.listen(refused.add);
    try {
      rig.control.setMode(InteractionMode.record);
      rig.engine
        ..stopped.add(1)
        ..publish();
      await rig.poll();
      rig.link.press(PedalButton.track2, down: true);
      await _pump(const Duration(milliseconds: 850));
      rig.link.press(PedalButton.track2, down: false);
      await rig.poll();
      expect(rig.engine.plays, isEmpty);
      expect(refused, [1]);
    } finally {
      await subscription.cancel();
      await rig.close();
    }
  });

  test('a hand-off from a take starts a stopped transposed track', () async {
    final rig = await enter(pitches: {1: 2});
    try {
      rig.control.setMode(InteractionMode.record);
      rig.engine
        ..overdubbing.add(0)
        ..stopped.add(1)
        ..publish();
      await rig.poll();
      rig.control.trackPressed(1);
      expect(rig.engine.records, [0, 1]);
      expect(rig.engine.plays, [1]);
    } finally {
      await rig.close();
    }
  });

  test('Transpose does not come back while a transposed track is '
      'overdubbed', () async {
    final rig = await enter(pitches: {1: 2});
    try {
      await hold(rig, PedalButton.recPlay);
      rig.engine
        ..overdubbing.add(1)
        ..publish();
      await rig.poll();
      await hold(rig, PedalButton.recPlay);
      expect(rig.engine.bypasses, [true]);
      expect(rig.control.state.footTransposeFailure, 1);
      expect(rig.control.state.footTransposeRefusal, FootTransposeRefusal.busy);
      rig.engine
        ..overdubbing.clear()
        ..publish();
      await rig.poll();
      await hold(rig, PedalButton.recPlay);
      expect(rig.engine.bypasses, [true, false]);
    } finally {
      await rig.close();
    }
  });

  test(
    'a step at the limit does not undo the one still being answered',
    () async {
      final rig = await enter(pitches: {0: 11});
      final actions = FootTransposeActions(repository: rig.looper);
      try {
        rig.engine.slow = true;
        final first = actions.step({0}, 1);
        final second = actions.step({0}, 1);
        await _pump(const Duration(milliseconds: 30));
        rig.engine.answer();
        expect(await first, isNull);
        expect(await second, FootTransposeRefusal.limit);
        await rig.poll();
        expect(stored(rig, 0), 12);
      } finally {
        await rig.close();
      }
    },
  );

  test('a step waiting for its turn leaves a new Session alone', () async {
    final rig = await enter(pitches: {0: 2});
    final actions = FootTransposeActions(repository: rig.looper);
    try {
      rig.engine.slow = true;
      final first = actions.step({0}, 1);
      final second = actions.step({0}, 1);
      await _pump(const Duration(milliseconds: 30));
      rig.looper.revision = 9;
      rig.engine.answer();
      await first;
      expect(await second, isNull);
      expect(rig.engine.steps, [(0, 1)]);
    } finally {
      await rig.close();
    }
  });

  test('Exit returns to Tracks and keeps the pitches', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.clear);
      await tap(rig, PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.record);
      expect(stored(rig, 0), 1);
    } finally {
      await rig.close();
    }
  });

  test('a busy track holds the whole selection, reported once', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track2);
      rig.engine
        ..overdubbing.add(1)
        ..publish();
      await rig.poll();
      await tap(rig, PedalButton.clear);
      expect(rig.engine.steps, isEmpty);
      expect(rig.control.state.footTransposeFailure, 1);
      expect(rig.control.state.footTransposeRefusal, FootTransposeRefusal.busy);
      rig.engine
        ..overdubbing.clear()
        ..receipt = le.EngineResult.notReady
        ..publish();
      await rig.poll();
      await tap(rig, PedalButton.clear);
      expect(rig.engine.steps, [(0, 1), (1, 1)]);
      expect(rig.control.state.footTransposeFailure, 2);
    } finally {
      await rig.close();
    }
  });

  test('a track the engine alone refuses puts the others back', () async {
    final rig = await enter(pitches: {0: 2, 1: -3});
    try {
      await tap(rig, PedalButton.track2);
      rig.engine.fading.add(1);
      await tap(rig, PedalButton.clear);
      await rig.poll();
      expect([stored(rig, 0), stored(rig, 1)], [2, -3]);
      expect(rig.control.state.footTransposeFailure, 1);
      await hold(rig, PedalButton.clear);
      await rig.poll();
      expect([stored(rig, 0), stored(rig, 1)], [2, -3]);
      expect(rig.control.state.footTransposeFailure, 2);
    } finally {
      await rig.close();
    }
  });

  test(
    'a change whose receipt came too late is put back with the rest',
    () async {
      final rig = await enter(pitches: {0: 2, 1: -3});
      try {
        await tap(rig, PedalButton.track2);
        rig.engine.late.add(1);
        await tap(rig, PedalButton.clear);
        await _pump(const Duration(milliseconds: 700));
        await rig.poll();
        expect([stored(rig, 0), stored(rig, 1)], [2, -3]);
        expect(rig.engine.installs, containsAll([(0, 2), (1, -3)]));
      } finally {
        await rig.close();
      }
    },
  );

  test('a change another Session interrupts leaves its tracks alone', () async {
    final rig = await enter(pitches: {0: 2});
    try {
      rig.engine.late.add(0);
      await tap(rig, PedalButton.clear);
      rig.looper.revision = 9;
      await _pump(const Duration(milliseconds: 700));
      await rig.poll();
      expect(rig.engine.steps, [(0, 1)]);
      expect(rig.engine.installs, isEmpty);
      expect(rig.control.state.footTransposeFailure, 0);
    } finally {
      await rig.close();
    }
  });

  test(
    'Record / Play starts and closes a take on contact, with no Hold',
    () async {
      final rig = await enter(recorded: const {1});
      try {
        rig.press(PedalButton.recPlay);
        expect(rig.engine.records, [0]);
        await _pump(const Duration(milliseconds: 850));
        rig.release(PedalButton.recPlay);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.engine.records, [0]);
        expect(rig.engine.bypasses, isEmpty);
        rig.engine
          ..recorded.add(0)
          ..overdubbing.add(0)
          ..publish();
        await rig.poll();
        rig.press(PedalButton.recPlay);
        expect(rig.engine.records, [0, 0]);
        rig.release(PedalButton.recPlay);
      } finally {
        await rig.close();
      }
    },
  );

  test('a cleared track leaves the selection, and a new Session starts with '
      'none', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track2);
      rig.engine
        ..recorded.remove(0)
        ..publish();
      await rig.poll();
      expect(selected(rig), {1});
      rig.looper.revision = 9;
      rig.engine
        ..recorded.add(2)
        ..publish();
      await rig.poll();
      expect(selected(rig), isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('a change is refused while the power-off dialog is up', () async {
    final rig = await enter();
    try {
      rig.powerOffUp = true;
      await tap(rig, PedalButton.clear);
      rig.control.activateFootTransposePedal(PedalButton.clear);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.steps, isEmpty);
      rig.powerOffUp = false;
      rig.control.activateFootTransposePedal(PedalButton.clear);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.steps, [(0, 1)]);
    } finally {
      await rig.close();
    }
  });

  test('the selected tracks and Bank B are lit', () async {
    final rig = await enter();
    try {
      int mask() => rig.link.lastFrame!.onMask;
      expect(mask() & (1 << PedalButton.track1.index), isNonZero);
      expect(mask() & (1 << PedalButton.track2.index), 0);
      await tap(rig, PedalButton.bank);
      expect(mask() & (1 << PedalButton.track1.index), 0);
      expect(mask() & (1 << PedalButton.bank.index), isNonZero);
    } finally {
      await rig.close();
    }
  });

  group('assigned Transpose steps', () {
    const up = TrackOperationAction(
      operation: TrackOperation.transposeUp,
      scope: AllTracksScope(),
    );
    const down = TrackOperationAction(
      operation: TrackOperation.transposeDown,
      scope: FixedTrackScope(1),
    );

    Future<_Rig> assigned() async {
      final rig = _Rig();
      await rig.poll();
      await rig.control.setPedalSetup(
        const PedalSetup()
            .withCustom(
              PedalButton.undo,
              bank: 0,
              pair: const ControlGesturePair(press: down),
            )
            .withCustom(
              PedalButton.clear,
              bank: 0,
              pair: const ControlGesturePair(press: up),
            ),
      );
      rig.control.setMode(InteractionMode.custom);
      return rig;
    }

    Future<void> stomp(_Rig rig, PedalButton button) async {
      rig.link.press(button, down: true);
      await _pump(const Duration(milliseconds: 50));
      rig.link.press(button, down: false);
      await _pump(const Duration(milliseconds: 30));
      await rig.poll();
    }

    test('move their targets from a Custom pedal', () async {
      final rig = await assigned();
      try {
        await stomp(rig, PedalButton.clear);
        expect(rig.engine.steps, [(0, 1), (1, 1), (4, 1)]);
        await stomp(rig, PedalButton.undo);
        expect(rig.engine.steps.last, (1, -1));
        expect(rig.control.state.footTransposeFailure, 0);
      } finally {
        await rig.close();
      }
    });

    test('say why they moved nothing, once', () async {
      final rig = await assigned();
      try {
        rig.engine
          ..pitches[1] = -12
          ..publish();
        await rig.poll();
        await stomp(rig, PedalButton.undo);
        expect(rig.engine.steps, isEmpty);
        expect(rig.control.state.footTransposeFailure, 1);
        expect(
          rig.control.state.footTransposeRefusal,
          FootTransposeRefusal.limit,
        );
        rig.engine
          ..recorded.clear()
          ..publish();
        await rig.poll();
        await stomp(rig, PedalButton.clear);
        expect(rig.control.state.footTransposeFailure, 2);
        expect(
          rig.control.state.footTransposeRefusal,
          FootTransposeRefusal.empty,
        );
        // One cause, one notice: the generic assigned refusal stays quiet.
        expect(rig.control.state.assignedActionFailure, 0);
      } finally {
        await rig.close();
      }
    });

    test('parse back', () {
      for (final action in [up, down]) {
        expect(ControlAction.tryParse(action.key), action);
      }
      expect(
        ControlAction.tryParse('mode:transpose'),
        const ModeAction(InteractionMode.transpose),
      );
    });
  });
}
