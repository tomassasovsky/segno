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
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// Eight tracks, those in [recorded] playing and those in [recording]
/// writing a take.
class _Engine extends FakeAudioEngine {
  new(this.recorded);

  final Set<int> recorded;
  final recording = <int>{};
  final records = <int>[];

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (recorded.contains(channel) || recording.contains(channel))
          TrackSnapshot(
            state: recording.contains(channel)
                ? le.TrackState.overdubbing
                : le.TrackState.playing,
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

  @override
  le.EngineResult record({int channel = 0}) {
    records.add(channel);
    return super.record(channel: channel);
  }
}

typedef _Sent = ({SelectedRender render, int destination, bool keepSources});

/// A repository whose Bounces the test answers; what it does with one is its
/// own suite's (`packages/looper_repository/test/bounce_test.dart`).
class _Looper extends LooperRepository {
  new({required super.engine, required super.ticker});

  int? revision;

  @override
  int get sessionRevision => revision ?? super.sessionRevision;

  /// The engine's verdict on any render.
  EngineResult verdict = EngineResult.ok;

  /// Why the next Bounce does not start.
  EngineResult refusal = EngineResult.ok;

  final sent = <_Sent>[];
  final progress = <StreamController<RenderProgress>>[];
  final outcomes = <Completer<BounceOutcome>>[];
  int cancels = 0;

  /// The Bounce that Undo, and Redo, reaches.
  BounceRecovery? undoStep;
  BounceRecovery? redoStep;

  /// Holds the next recovery's answer.
  Completer<void>? recovering;
  final recoveries = <(int, {bool redo})>[];

  @override
  SelectedRenderMeasurement measureBounce(SelectedRender render) => (
    result: verdict,
    plan: verdict.isOk
        ? SelectedRenderPlan(
            frames: 96000,
            seconds: 2,
            commonCycle: render.lengthBars == null,
            beats: 16,
            bars: 4,
          )
        : null,
  );

  @override
  ({EngineResult result, BounceRun? run}) bounce(
    SelectedRender render, {
    required int destination,
    required bool keepSources,
  }) {
    if (!refusal.isOk) return (result: refusal, run: null);
    sent.add((
      render: render,
      destination: destination,
      keepSources: keepSources,
    ));
    final steps = StreamController<RenderProgress>();
    final outcome = Completer<BounceOutcome>();
    progress.add(steps);
    outcomes.add(outcome);
    return (
      result: EngineResult.ok,
      run: BounceRun(
        progress: steps.stream,
        outcome: outcome.future,
        cancel: () => cancels++,
      ),
    );
  }

  @override
  BounceRecovery? latestBounce({required bool redo}) =>
      redo ? redoStep : undoStep;

  @override
  bool? bounceInPlace(BounceRecord bounce) =>
      identical(bounce, undoStep?.bounce)
      ? true
      : identical(bounce, redoStep?.bounce)
      ? false
      : null;

  @override
  Future<EngineResult> undoBounce({required int channel}) async {
    recoveries.add((channel, redo: false));
    await recovering?.future;
    if (!undoStep!.ready) return EngineResult.tracksChanged;
    redoStep = undoStep;
    undoStep = null;
    return EngineResult.ok;
  }

  @override
  Future<EngineResult> redoBounce({required int channel}) async {
    recoveries.add((channel, redo: true));
    undoStep = redoStep;
    redoStep = null;
    return EngineResult.ok;
  }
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
    control.footBouncePressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footBounceReleased(button, contact);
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
  late _Rig rig;

  Future<void> enter({Set<int> recorded = const {0, 1, 4}}) async {
    rig = _Rig(recorded: recorded);
    addTearDown(() => rig.close());
    await rig.poll();
    rig.control.setMode(InteractionMode.bounce);
    await _pump();
  }

  FootBounceSelection bounce() => rig.control.state.footBounce;

  Future<void> tap(PedalButton button) async {
    rig.press(button);
    await _pump();
    rig.release(button);
    await _pump();
  }

  Future<void> tapAll(List<PedalButton> buttons) async {
    for (final button in buttons) {
      await tap(button);
    }
  }

  const commit = [
    PedalButton.track1,
    PedalButton.track2,
    PedalButton.recPlay,
    PedalButton.track3,
    PedalButton.recPlay,
  ];

  /// Answers the running Bounce, which can then be undone.
  Future<void> land() async {
    final sent = rig.looper.sent.last;
    rig.looper.undoStep = (
      bounce: BounceRecord(
        render: sent.render,
        destination: sent.destination,
        keepSources: sent.keepSources,
      ),
      ready: true,
    );
    rig.looper.outcomes.last.complete(
      const BounceOutcome(result: EngineResult.ok),
    );
    await _pump();
  }

  test('track pedals pick sources across the banks', () async {
    await enter();
    expect(bounce().keepSources, isTrue);
    expect(bounce().render.tails, RenderTailRule.wrap);
    await tapAll([
      PedalButton.track1,
      PedalButton.track2,
      // Empty.
      PedalButton.track3,
      PedalButton.bank,
      PedalButton.track1,
    ]);
    expect(bounce().render.sources, {0, 1, 4});
    await tapAll([PedalButton.bank, PedalButton.track2]);
    expect(bounce().render.sources, {0, 4});
    expect(rig.looper.sent, isEmpty);
  });

  test('Next waits for a render the engine can make', () async {
    await enter();
    await tap(PedalButton.recPlay);
    expect(bounce().step, FootBounceStep.sources);
    rig.looper.verdict = EngineResult.noCommonCycle;
    await tapAll([PedalButton.track1, PedalButton.recPlay]);
    expect(bounce().step, FootBounceStep.sources);
    expect(bounce().verdict, EngineResult.noCommonCycle);
    rig.looper.verdict = EngineResult.ok;
    await rig.poll();
    await tap(PedalButton.recPlay);
    expect(bounce().step, FootBounceStep.destination);
  });

  test('nothing is sent before Rec/Play on a chosen destination', () async {
    await enter();
    await tapAll([
      PedalButton.track1,
      PedalButton.recPlay,
      // No destination yet.
      PedalButton.recPlay,
      PedalButton.track2,
      PedalButton.track4,
    ]);
    expect(rig.looper.sent, isEmpty);
    expect(bounce().destination, 3);
    await tap(PedalButton.recPlay);
    final sent = rig.looper.sent.single;
    expect(sent.destination, 3);
    expect(sent.keepSources, isTrue);
    expect(sent.render, const SelectedRender(sources: {0}));
    expect(bounce().step, FootBounceStep.bouncing);
  });

  test('Clear sets the tails, then whether the sources stay', () async {
    await enter();
    await tapAll([
      PedalButton.track1,
      PedalButton.clear,
      PedalButton.recPlay,
      PedalButton.clear,
      PedalButton.track2,
      PedalButton.recPlay,
    ]);
    final sent = rig.looper.sent.single;
    expect(sent.render.tails, RenderTailRule.cut);
    expect(sent.keepSources, isFalse);
    expect(rig.engine.clearCalls, 0);
  });

  test('Back keeps the sources and forgets the destination', () async {
    await enter();
    await tapAll([
      PedalButton.track1,
      PedalButton.recPlay,
      PedalButton.track3,
      PedalButton.stop,
    ]);
    expect(bounce().step, FootBounceStep.sources);
    expect(bounce().render.sources, {0});
    expect(bounce().destination, isNull);
  });

  test('a source that records stops the Bounce and keeps the choice', () async {
    await enter();
    await tapAll([PedalButton.track1, PedalButton.recPlay, PedalButton.track3]);
    rig.engine
      ..recording.add(0)
      ..publish();
    rig.looper.verdict = EngineResult.notReady;
    await rig.poll();
    await tapAll([PedalButton.recPlay, PedalButton.track1]);
    expect(rig.looper.sent, isEmpty);
    expect(bounce().render.sources, {0});
    expect(bounce().destination, 2);
  });

  test('while it is made only Exit works, and Exit cancels', () async {
    await enter();
    await tapAll(commit);
    rig.looper.progress.single.add(
      const RenderProgress(phase: RenderPhase.rendering, permille: 424),
    );
    await _pump();
    expect(bounce().percent, 42);
    final before = bounce();
    await tapAll([
      PedalButton.recPlay,
      PedalButton.stop,
      PedalButton.undo,
      PedalButton.clear,
      PedalButton.bank,
      PedalButton.track1,
    ]);
    expect(bounce(), before);
    expect(rig.looper.sent, hasLength(1));
    expect(rig.looper.cancels, 0);
    await tap(PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.record);
    expect(rig.looper.cancels, 1);
    rig.looper.outcomes.single.complete(
      const BounceOutcome(result: EngineResult.ok, cancelled: true),
    );
    await _pump();
    expect(rig.control.state.footBounceNotices, 0);
  });

  test(
    'one that went in as the mode was left says so and can be undone',
    () async {
      await enter();
      await tapAll([...commit, PedalButton.mode]);
      await land();
      expect(rig.control.state.footBounceNotice, FootBounceNotice.landed);
      expect(rig.control.state.footBounceNoticeTrack, 2);
      rig.control.setMode(InteractionMode.bounce);
      await _pump();
      expect(bounce().step, FootBounceStep.sources);
      expect(bounce().undo, isNotNull);
    },
  );

  test('a refused Bounce says why once and keeps the choice', () async {
    await enter();
    await tapAll(commit);
    rig.looper.outcomes.single.complete(
      const BounceOutcome(result: EngineResult.modeMismatch),
    );
    await _pump();
    await rig.poll();
    expect(rig.control.state.footBounceNotices, 1);
    expect(rig.control.state.footBounceNotice, FootBounceNotice.modeMismatch);
    expect(bounce().step, FootBounceStep.destination);
    expect(bounce().render.sources, {0, 1});
    expect(bounce().destination, 2);

    rig.looper.refusal = EngineResult.alreadyRunning;
    await tap(PedalButton.recPlay);
    expect(rig.control.state.footBounceNotices, 2);
    expect(rig.control.state.footBounceNotice, FootBounceNotice.busy);
    expect(bounce().step, FootBounceStep.destination);
  });

  test('Undo takes it back, and holding Undo only redoes', () async {
    await enter();
    await tapAll(commit);
    await land();
    expect(bounce().step, FootBounceStep.done);
    expect(bounce().route!.destination, 2);
    // Done: the tracks and Rec/Play are inert.
    await tapAll([PedalButton.recPlay, PedalButton.track1, PedalButton.bank]);
    expect(rig.looper.sent, hasLength(1));
    expect(rig.control.state.activeBank, 0);

    await tap(PedalButton.undo);
    expect(rig.looper.recoveries, [(2, redo: false)]);
    expect(bounce().undone, isTrue);
    expect(bounce().undo, isNull);

    rig.press(PedalButton.undo);
    await _pump(const Duration(milliseconds: 900));
    rig.release(PedalButton.undo);
    await _pump();
    expect(rig.looper.recoveries, [(2, redo: false), (2, redo: true)]);
    expect(bounce().undone, isFalse);

    await tap(PedalButton.clear);
    expect(bounce().step, FootBounceStep.sources);
    expect(bounce().render.sources, isEmpty);
    expect(bounce().undo, isNotNull);
  });

  test('a long press with nothing to redo still undoes', () async {
    await enter();
    await tapAll(commit);
    await land();
    rig.press(PedalButton.undo);
    await _pump(const Duration(milliseconds: 900));
    rig.release(PedalButton.undo);
    await _pump();
    expect(rig.looper.recoveries, [(2, redo: false)]);
    expect(bounce().undone, isTrue);
  });

  test('the face follows an Undo from another control', () async {
    await enter();
    await tapAll(commit);
    await land();
    rig.looper
      ..redoStep = rig.looper.undoStep
      ..undoStep = null;
    rig.engine
      ..recorded.remove(1)
      ..publish();
    await rig.poll();
    expect(bounce().step, FootBounceStep.done);
    expect(bounce().undone, isTrue);
  });

  test('a slow Undo leaves a new choice alone', () async {
    await enter();
    await tapAll(commit);
    await land();
    final answer = rig.looper.recovering = Completer<void>();
    await tapAll([PedalButton.undo, PedalButton.clear, PedalButton.track1]);
    answer.complete();
    await _pump();
    expect(bounce().step, FootBounceStep.sources);
    expect(bounce().render.sources, {0});
    expect(bounce().undo, isNull);
    expect(bounce().redo, isNotNull);
  });

  test('Clear all ends the Bounce being made', () async {
    await enter();
    await tapAll(commit);
    await rig.control.clearAll();
    expect(rig.looper.cancels, 1);
    rig.looper.outcomes.single.complete(
      const BounceOutcome(result: EngineResult.tracksChanged),
    );
    await _pump();
    expect(rig.control.state.footBounceNotices, 0);
  });

  test('nothing records over a cleared source by itself', () async {
    await enter();
    await tapAll([
      PedalButton.track1,
      PedalButton.recPlay,
      PedalButton.track3,
      PedalButton.clear,
    ]);
    // The foot stays on Rec/Play while the Bounce goes in, and after Exit.
    rig.press(PedalButton.recPlay);
    await _pump();
    expect(rig.looper.sent.single.keepSources, isFalse);
    rig.engine
      ..recorded.remove(0)
      ..publish();
    await land();
    await rig.poll();
    await tap(PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.record);
    rig.release(PedalButton.recPlay);
    await _pump(const Duration(milliseconds: 50));
    await rig.poll();
    expect(rig.engine.records, isEmpty);
  });

  test('another Session forgets the flow', () async {
    await enter();
    await tapAll([PedalButton.track1, PedalButton.recPlay]);
    rig.looper.revision = rig.looper.sessionRevision + 1;
    rig.engine
      ..recorded.remove(1)
      ..publish();
    await rig.poll();
    expect(bounce(), const FootBounceSelection());
  });

  test('the length is set in the first step alone', () async {
    await enter();
    await tap(PedalButton.track1);
    rig.control.setFootBounceLength(8);
    expect(bounce().render.lengthBars, 8);
    rig.control.setFootBounceLength(null);
    expect(bounce().render.lengthBars, isNull);
    await tap(PedalButton.recPlay);
    rig.control.setFootBounceLength(8);
    expect(bounce().render.lengthBars, isNull);
  });
}
