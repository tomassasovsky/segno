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
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, PerformanceRenderProgress, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

/// Tracks 1 and 2 are recorded; the rest are empty.
class _Engine extends FakeAudioEngine {
  /// A result [record] returns instead of recording.
  le.EngineResult? recordResult;

  @override
  le.EngineResult record({int channel = 0}) =>
      recordResult ?? super.record(channel: channel);

  /// The channels a clear reached.
  final cleared = <int>{};

  @override
  le.EngineResult clearUndoable({int channel = 0}) {
    cleared.add(channel);
    return super.clearUndoable(channel: channel);
  }

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (channel < 2)
          const TrackSnapshot(
            state: le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: 1,
            rms: 0,
            peak: 0,
          )
        else
          const TrackSnapshot.empty(),
    ],
  );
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
  new({ExternalJackSetup? jack, String? storedSetup}) {
    engine.publish();
    if (storedSetup != null) store.values['pedal.setup'] = storedSetup;
    if (jack != null) {
      store.values['pedal.setup'] = const PedalSetup()
          .copyWith(
            external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: jack}),
          )
          .encode();
    }
    looper = LooperRepository(engine: engine, ticker: ticks.stream)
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
      sessions: sessions
        ..commands.listen((command) {
          if (command is NewSessionCommand) newLoops++;
          if (command is SaveSessionCommand) saves++;
        }),
    );
    recorder = PerformanceRecorderCubit(
      performance: performance,
      freeSpaceBytes: (_) async => freeBytes,
      takeLocked: () => powerOffUp,
    );
    _toggles = answerPerformanceToggles(control, recorder);
    link.hello();
  }

  final engine = _Engine();
  final store = FakeKeyValueStore();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  final sessions = SessionControls();
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final _Midi midi;
  late final ControllerRepository controller;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final ControlCubit control;
  late final PerformanceRecorderCubit recorder;
  late final StreamSubscription<ControlState> _toggles;

  /// The power-off route is up: takes and performance actions are locked.
  bool powerOffUp = false;

  /// How often the session layer was asked for a New session and for a Save.
  int newLoops = 0;
  int saves = 0;

  /// The free room on the exports volume; null is unknown.
  int? freeBytes;

  final _contacts = <PedalButton, Object>{};
  void press(PedalButton button) {
    final contact = Object();
    _contacts[button] = contact;
    control.footCustomPressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footCustomReleased(button, contact);
  }

  void cancel(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footCustomCancelled(button, contact);
  }

  /// Stomps the physical switch.
  Future<void> stomp(PedalButton button) async {
    link.press(button, down: true);
    await _pump(const Duration(milliseconds: 50));
    link.press(button, down: false);
    await _pump(const Duration(milliseconds: 30));
    await poll();
  }

  /// Lets the repository poll the published snapshot.
  Future<void> poll() async {
    ticks.add(null);
    await _pump();
  }

  /// The generic assigned-action notices so far, in order.
  final refused = <ControlAction>[];
  StreamSubscription<ControlState>? _notices;

  void watchNotices() {
    var count = control.state.assignedActionFailure;
    _notices = control.stream.listen((state) {
      if (state.assignedActionFailure == count) return;
      count = state.assignedActionFailure;
      refused.add(state.assignedActionRefusal!);
    });
  }

  bool lit(PedalButton button) =>
      link.lastFrame!.onMask & (1 << button.index) != 0;

  Future<void> close() async {
    unawaited(_notices?.cancel());
    await _toggles.cancel();
    await control.close();
    await recorder.close();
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

/// The arm writes its directory before it calls the engine. A fixed pause
/// loses that race when the sync is slow.
Future<void> _untilPerfArmed(_Rig rig) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (rig.engine.perfArmCalls == 0 && DateTime.now().isBefore(deadline)) {
    await _pump(const Duration(milliseconds: 20));
  }
}

const _future = UnavailableAction('future:thing');
const _undoFirst = TrackOperationAction(
  operation: TrackOperation.undo,
  scope: FixedTrackScope(0),
);

void main() {
  Future<_Rig> enter(PedalSetup setup) async {
    final rig = _Rig();
    await rig.poll();
    await rig.control.setPedalSetup(setup);
    rig.control.setMode(InteractionMode.custom);
    await _pump();
    rig.watchNotices();
    return rig;
  }

  group('the on-screen contact', () {
    final setup = const PedalSetup()
        .withCustom(
          PedalButton.track1,
          bank: 0,
          pair: const ControlGesturePair(
            press: SelectTrackAction(2),
            hold: SelectTrackAction(3),
          ),
        )
        .withCustom(
          PedalButton.track1,
          bank: 1,
          pair: const ControlGesturePair(press: SelectTrackAction(6)),
        );

    test('a tap runs the Press for the bank in view', () async {
      final rig = await enter(setup);
      try {
        rig.press(PedalButton.track1);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.track1);
        await _pump();
        expect(rig.control.state.cursor, 2);
        rig.control.toggleBank();
        await _pump();
        rig.press(PedalButton.track1);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.track1);
        await _pump();
        expect(rig.control.state.cursor, 6);
      } finally {
        await rig.close();
      }
    });

    test('a hold runs the Hold', () async {
      final rig = await enter(setup);
      try {
        rig.press(PedalButton.track1);
        await _pump(const Duration(milliseconds: 900));
        rig.release(PedalButton.track1);
        await _pump();
        expect(rig.control.state.cursor, 3);
      } finally {
        await rig.close();
      }
    });

    test('a cancelled contact runs nothing', () async {
      final rig = await enter(setup);
      try {
        rig.press(PedalButton.track1);
        await _pump(const Duration(milliseconds: 50));
        rig.cancel(PedalButton.track1);
        await _pump(const Duration(milliseconds: 900));
        expect(rig.control.state.cursor, 0);
        // The switch takes the next contact.
        rig.press(PedalButton.track1);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.track1);
        await _pump();
        expect(rig.control.state.cursor, 2);
      } finally {
        await rig.close();
      }
    });

    test('a contact outside Custom mode is not admitted', () async {
      final rig = await enter(setup);
      try {
        rig.control.setMode(InteractionMode.record);
        await _pump();
        // A stale face's MODE contact would otherwise cycle the Record
        // surface's mode.
        rig.press(PedalButton.mode);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.mode);
        await _pump();
        expect(rig.control.state.mode, InteractionMode.record);
      } finally {
        await rig.close();
      }
    });

    test(
      'semantic activation runs the Press, the Hold, MODE and Bank',
      () async {
        final rig = await enter(setup);
        try {
          rig.control.activateFootCustomPedal(PedalButton.track1);
          await _pump();
          expect(rig.control.state.cursor, 2);
          rig.control.activateFootCustomPedal(PedalButton.track1, hold: true);
          await _pump();
          expect(rig.control.state.cursor, 3);
          // An unassigned switch does nothing and says nothing.
          rig.control.activateFootCustomPedal(PedalButton.stop);
          await _pump();
          expect(rig.refused, isEmpty);
          rig.control.activateFootCustomPedal(PedalButton.bank);
          await _pump();
          expect(rig.control.state.activeBank, 1);
          rig.control.activateFootCustomPedal(PedalButton.mode);
          await _pump();
          expect(rig.control.state.mode, InteractionMode.record);
        } finally {
          await rig.close();
        }
      },
    );

    test(
      'semantic activation is refused while the power-off dialog is up',
      () async {
        final rig = await enter(setup);
        try {
          rig.powerOffUp = true;
          rig.control.activateFootCustomPedal(PedalButton.track1);
          rig.control.activateFootCustomPedal(PedalButton.mode);
          await _pump();
          expect(rig.control.state.cursor, 0);
          expect(rig.control.state.mode, InteractionMode.custom);
        } finally {
          await rig.close();
        }
      },
    );
  });

  group('a console that never saved a pedal setup (#1908)', () {
    test('loads the default map and stores it', () async {
      final rig = _Rig();
      try {
        await rig.control.load();
        await rig.poll();
        expect(rig.control.state.pedalSetup, PedalSetup.fresh);
        expect(rig.store.values['pedal.setup'], PedalSetup.fresh.encode());
        rig.control.setMode(InteractionMode.custom);
        await _pump();
        // Every editable switch is published to the face; none is lit
        // until a contact or the state its action shows.
        expect(rig.control.state.customLit.keys.toSet(), {
          for (final button in PedalButton.values)
            if (!PedalBindingKey.unbindable.contains(button)) button,
        });
      } finally {
        await rig.close();
      }
    });

    test('a tap on pedal 3 enters Fade and a hold enters Peel', () async {
      final rig = _Rig();
      try {
        await rig.control.load();
        await rig.poll();
        rig.control.setMode(InteractionMode.custom);
        await _pump();
        rig.press(PedalButton.track3);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.track3);
        await _pump();
        expect(rig.control.state.mode, InteractionMode.fade);

        rig.control.setMode(InteractionMode.custom);
        await _pump();
        rig.press(PedalButton.track3);
        await _pump(const Duration(milliseconds: 900));
        rig.release(PedalButton.track3);
        await _pump();
        expect(rig.control.state.mode, InteractionMode.peel);
      } finally {
        await rig.close();
      }
    });

    test('Clear on contact-and-release clears only the selected track, and '
        'held clears every track', () async {
      final rig = _Rig();
      try {
        await rig.control.load();
        await rig.poll();
        rig.control.setMode(InteractionMode.custom);
        await _pump();
        rig.press(PedalButton.clear);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.clear);
        await _pump();
        expect(rig.engine.cleared, {0});
        expect(rig.control.state.mode, InteractionMode.custom);

        rig.engine.cleared.clear();
        rig.press(PedalButton.clear);
        await _pump(const Duration(milliseconds: 1400));
        rig.release(PedalButton.clear);
        await _pump();
        expect(rig.engine.cleared, containsAll([0, 1]));
      } finally {
        await rig.close();
      }
    });

    test('bank B: pedal 1 enters Multiply, held Divide, and pedal 2 '
        'Sessions', () async {
      final rig = _Rig();
      try {
        await rig.control.load();
        await rig.poll();
        for (final (button, ms, mode) in [
          (PedalButton.track1, 50, InteractionMode.multiply),
          (PedalButton.track1, 900, InteractionMode.divide),
          (PedalButton.track2, 50, InteractionMode.sessions),
        ]) {
          rig.control
            ..setMode(InteractionMode.custom)
            ..browseBank(1);
          await _pump();
          rig.press(button);
          await _pump(Duration(milliseconds: ms));
          rig.release(button);
          await _pump();
          expect(rig.control.state.mode, mode);
        }
      } finally {
        await rig.close();
      }
    });

    test('Record / Play, with no Hold beside it, acts on contact and '
        'lights while held', () async {
      final rig = _Rig();
      try {
        await rig.control.load();
        await rig.poll();
        rig.control.setMode(InteractionMode.custom);
        await _pump();
        expect(rig.engine.recordCalls, 0);
        rig.press(PedalButton.recPlay);
        await _pump();
        expect(rig.engine.recordCalls, 1);
        expect(rig.lit(PedalButton.recPlay), isTrue);
        rig.release(PedalButton.recPlay);
      } finally {
        await rig.close();
      }
    });

    test('a saved setup with nothing on Custom loads with nothing on '
        'Custom', () async {
      final rig = _Rig(storedSetup: const PedalSetup().encode());
      try {
        await rig.control.load();
        await rig.poll();
        expect(rig.control.state.pedalSetup.hasCustomAssignments, isFalse);
        rig.control.setMode(InteractionMode.custom);
        await _pump();
        rig.press(PedalButton.track3);
        await _pump(const Duration(milliseconds: 50));
        rig.release(PedalButton.track3);
        await _pump();
        expect(rig.control.state.mode, InteractionMode.custom);
      } finally {
        await rig.close();
      }
    });
  });

  test('the face and the switch LEDs read one published value', () async {
    final rig = await enter(
      const PedalSetup().withCustom(
        PedalButton.clear,
        bank: 0,
        pair: const ControlGesturePair(press: SelectTrackAction(1)),
      ),
    );
    try {
      void expectParity() {
        for (final button in PedalButton.values) {
          if (button == PedalButton.mode || button == PedalButton.bank) {
            continue;
          }
          expect(
            rig.control.state.customLit[button] ?? false,
            rig.lit(button),
            reason: button.name,
          );
        }
      }

      expect(rig.control.state.customLit[PedalButton.clear], isFalse);
      expectParity();
      await rig.stomp(PedalButton.clear);
      expect(rig.control.state.cursor, 1);
      expect(rig.control.state.customLit[PedalButton.clear], isTrue);
      expectParity();
      rig.control.selectTrack(0);
      await _pump();
      expect(rig.control.state.customLit[PedalButton.clear], isFalse);
      expectParity();
      // Outside Custom the face is gone and nothing is published.
      rig.control.setMode(InteractionMode.record);
      await _pump();
      expect(rig.control.state.customLit, isEmpty);
    } finally {
      await rig.close();
    }
  });

  group('a refused assignment says so once', () {
    test('an action this build cannot run, from a Custom switch', () async {
      final rig = await enter(
        const PedalSetup().withCustom(
          PedalButton.stop,
          bank: 0,
          pair: const ControlGesturePair(press: _future),
        ),
      );
      try {
        await rig.stomp(PedalButton.stop);
        expect(rig.refused, [_future]);
      } finally {
        await rig.close();
      }
    });

    test('an action the rig refuses, from a Custom switch', () async {
      final rig = await enter(
        const PedalSetup().withCustom(
          PedalButton.undo,
          bank: 0,
          pair: const ControlGesturePair(press: _undoFirst),
        ),
      );
      try {
        await rig.stomp(PedalButton.undo);
        expect(rig.engine.undoCalls, 1);
        expect(rig.refused, isEmpty, reason: 'an accepted action is quiet');
        rig.engine.nextUndoResult = le.EngineResult.invalid;
        await rig.stomp(PedalButton.undo);
        expect(rig.engine.undoCalls, 2);
        expect(rig.refused, [_undoFirst]);
      } finally {
        await rig.close();
      }
    });

    test('an action that is refused later, from a Custom switch', () async {
      const solo = TrackOperationAction(
        operation: TrackOperation.solo,
        scope: FixedTrackScope(0),
      );
      final rig = await enter(
        const PedalSetup().withCustom(
          PedalButton.undo,
          bank: 0,
          pair: const ControlGesturePair(press: solo),
        ),
      );
      try {
        // A session change holds the mix: the Solo is turned away once the
        // mix answers.
        final held = Completer<void>();
        final exclusive = rig.mix.runExclusive(() => held.future);
        await rig.stomp(PedalButton.undo);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.refused, [solo]);
        held.complete();
        await exclusive;
        await rig.stomp(PedalButton.undo);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.refused, [solo], reason: 'an accepted Solo is quiet');
      } finally {
        await rig.close();
      }
    });

    test(
      'New session and Save session, from Custom switches, are handed to the '
      'session layer once a press and say nothing here (#1910)',
      () async {
        final rig = await enter(
          const PedalSetup()
              .withCustom(
                PedalButton.track1,
                bank: 0,
                pair: const ControlGesturePair(
                  press: CommandAction(ControlCommand.newLoop),
                ),
              )
              .withCustom(
                PedalButton.track2,
                bank: 0,
                pair: const ControlGesturePair(
                  press: CommandAction(ControlCommand.saveSession),
                ),
              ),
        );
        try {
          await rig.stomp(PedalButton.track1);
          expect((rig.newLoops, rig.saves), (1, 0));
          await rig.stomp(PedalButton.track2);
          expect((rig.newLoops, rig.saves), (1, 1));
          // The session's own notices say how it went.
          expect(rig.refused, isEmpty);

          rig.powerOffUp = true;
          await rig.stomp(PedalButton.track1);
          await rig.stomp(PedalButton.track2);
          expect((rig.newLoops, rig.saves), (1, 1));
          expect(rig.refused, isEmpty);
        } finally {
          await rig.close();
        }
      },
    );

    test('nothing is said while the power-off dialog is up', () async {
      final rig = await enter(
        const PedalSetup().withCustom(
          PedalButton.stop,
          bank: 0,
          pair: const ControlGesturePair(press: _future),
        ),
      );
      try {
        rig.powerOffUp = true;
        await rig.stomp(PedalButton.stop);
        expect(rig.refused, isEmpty);
      } finally {
        await rig.close();
      }
    });

    test('Fade, Reverse and Peel keep their own notice', () async {
      ControlGesturePair on(TrackOperation operation) => ControlGesturePair(
        press: TrackOperationAction(
          operation: operation,
          scope: const FixedTrackScope(2),
        ),
      );
      final rig = await enter(
        const PedalSetup()
            .withCustom(
              PedalButton.recPlay,
              bank: 0,
              pair: on(TrackOperation.fade),
            )
            .withCustom(
              PedalButton.stop,
              bank: 0,
              pair: on(TrackOperation.reverse),
            )
            .withCustom(
              PedalButton.undo,
              bank: 0,
              pair: on(TrackOperation.peel),
            ),
      );
      try {
        final before = rig.control.state;
        await rig.stomp(PedalButton.recPlay);
        await rig.stomp(PedalButton.stop);
        await rig.stomp(PedalButton.undo);
        final after = rig.control.state;
        expect(after.footFadeFailure, before.footFadeFailure + 1);
        expect(after.footReverseFailure, before.footReverseFailure + 1);
        expect(after.footPeelFailure, before.footPeelFailure + 1);
        expect(rig.refused, isEmpty);
      } finally {
        await rig.close();
      }
    });

    const perform = CommandAction(ControlCommand.recordPerformance);
    final performOnStop = const PedalSetup().withCustom(
      PedalButton.stop,
      bank: 0,
      pair: const ControlGesturePair(press: perform),
    );

    test('a performance arm the engine refuses says so once', () async {
      final rig = await enter(performOnStop);
      try {
        rig.engine.perfArmResult = le.EngineResult.invalid;
        await rig.stomp(PedalButton.stop);
        await _untilPerfArmed(rig);
        expect(rig.engine.perfArmCalls, 1);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.refused, [perform]);
        expect(rig.recorder.state, const PerformanceRecorderIdle());
        expect(rig.lit(PedalButton.stop), isFalse);
      } finally {
        await rig.close();
      }
    });

    test('a performance arm while a take still renders is refused with the '
        "recorder's reason, gets no second notice, and arms once the render "
        'is done (#1633)', () async {
      final rig = await enter(performOnStop);
      try {
        rig.engine.renderProgress = const PerformanceRenderProgress(
          done: false,
          progressPercent: 40,
        );
        await rig.stomp(PedalButton.stop);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.engine.perfArmCalls, 0);
        expect(
          rig.recorder.state,
          const PerformanceRecorderIdle(
            busyWith: PerformanceArmBusy.rendering,
            refusal: 1,
          ),
        );
        expect(rig.refused, isEmpty, reason: 'one cause, one notice');

        rig.engine.renderProgress = PerformanceRenderProgress.empty;
        await rig.stomp(PedalButton.stop);
        await _untilPerfArmed(rig);
        expect(rig.engine.perfArmCalls, 1);
        expect(rig.performance.armedDirectory, isNotNull);
        expect(rig.refused, isEmpty);
      } finally {
        await rig.close();
      }
    });

    test('a performance arm with too little room is refused before the '
        'engine, and says so in the recorder words', () async {
      final rig = await enter(performOnStop);
      try {
        rig.freeBytes = 1;
        await rig.stomp(PedalButton.stop);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.engine.perfArmCalls, 0);
        expect(
          rig.recorder.state,
          const PerformanceRecorderIdle(lowDiskBlocked: true, refusal: 1),
        );
        expect(rig.refused, isEmpty, reason: 'one cause, one notice');
        expect(rig.lit(PedalButton.stop), isFalse);
        // Room again: it arms, and says nothing.
        rig.freeBytes = null;
        await rig.stomp(PedalButton.stop);
        await _untilPerfArmed(rig);
        for (var i = 0; i < 200 && !rig.lit(PedalButton.stop); i++) {
          await _pump(const Duration(milliseconds: 10));
        }
        expect(rig.engine.perfArmCalls, 1);
        expect(rig.refused, isEmpty);
        expect(rig.lit(PedalButton.stop), isTrue);
      } finally {
        await rig.close();
      }
    });

    test('a Record / Play the looper refuses with its own notice gets no '
        'second one', () async {
      const recordPlay = CommandAction(ControlCommand.recordPlay);
      final rig = await enter(
        const PedalSetup().withCustom(
          PedalButton.undo,
          bank: 0,
          pair: const ControlGesturePair(press: recordPlay),
        ),
      );
      final announced = <int>[];
      final subscription = rig.looper.overdubRefusals.listen(announced.add);
      try {
        // Track 1 plays reversed: an overdub is refused, and the looper says
        // so itself.
        rig.engine.recordResult = le.EngineResult.reversed;
        await rig.stomp(PedalButton.undo);
        await _pump(const Duration(milliseconds: 30));
        expect(announced, [0]);
        expect(rig.refused, isEmpty);
        // A refusal the looper does not announce still gets the generic one.
        rig.engine.recordResult = le.EngineResult.invalid;
        await rig.stomp(PedalButton.undo);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.refused, [recordPlay]);
      } finally {
        await subscription.cancel();
        await rig.close();
      }
    });

    test('a CTRL switch, in Tracks mode', () async {
      for (final (action, expected) in [
        (_future, [_future]),
        (_undoFirst, [_undoFirst]),
      ]) {
        final rig = _Rig(
          jack: ExternalJackSetup(
            single: ExternalSwitchSetup(
              gestures: ControlGesturePair(press: action),
            ),
          ),
        );
        try {
          await rig.control.load();
          await rig.poll();
          rig
            ..engine.nextUndoResult = le.EngineResult.invalid
            ..watchNotices();
          for (final value in [0, 255]) {
            rig.link.emit(
              CtrlMessage(
                jack: PedalCtrlJack.ctrl1,
                kind: PedalCtrlKind.switchPedal,
                value: value,
              ),
            );
            await _pump(const Duration(milliseconds: 30));
          }
          expect(rig.refused, expected, reason: action.key);
        } finally {
          await rig.close();
        }
      }
    });

    test('a MIDI control, in Tracks mode', () async {
      for (final (key, expected) in [
        (_future.key, [_future]),
        (_undoFirst.key, [_undoFirst]),
      ]) {
        final rig = _Rig();
        try {
          await rig.control.load();
          await rig.poll();
          rig.engine.nextUndoResult = le.EngineResult.invalid;
          final owner = Object();
          rig.control.beginMidiEdit(device: 'test-midi', owner: owner);
          final saved = await rig.control.saveMidiMapping(
            MidiMapping(
              id: 'draft',
              source: MidiSource(
                device: 'test-midi',
                kind: ControllerSourceKind.midiCc,
                number: 21,
              ),
              behavior: MidiBehavior.momentary,
              controls: [MidiActionControl(key: key)],
            ),
            owner: owner,
            create: true,
          );
          expect(saved.saved, isTrue, reason: key);
          rig.control.endMidiEdit(owner);
          rig.watchNotices();
          rig.midi.push(21, 127);
          await _pump(const Duration(milliseconds: 30));
          expect(rig.refused, expected, reason: key);
        } finally {
          await rig.close();
        }
      }
    });
  });
  test('a built-in Custom switch adds no top-bar confirmation: its LEDs and '
      'the stage show it (SEG-116)', () async {
    final rig = await enter(
      const PedalSetup().withCustom(
        PedalButton.track1,
        bank: 0,
        pair: const ControlGesturePair(press: SelectTrackAction(2)),
      ),
    );
    final seen = <ExternalFeedback>[];
    final subscription = rig.control.externalFeedback.listen(seen.add);
    try {
      await rig.stomp(PedalButton.track1);
      expect(rig.control.state.cursor, 2);
      expect(seen, isEmpty);
    } finally {
      await subscription.cancel();
      await rig.close();
    }
  });

  group('the armed track, whose effects a player hears on its inputs '
      '(SEG-125)', () {
    late _Rig rig;

    setUp(() async {
      rig = _Rig();
      await rig.control.load();
      await rig.poll();
      rig.engine.armedTrackCalls.clear();
    });

    tearDown(() => rig.close());

    /// What the engine was told since the last call.
    List<int?> told() {
      final calls = [...rig.engine.armedTrackCalls];
      rig.engine.armedTrackCalls.clear();
      return calls;
    }

    Future<void> hold(PedalButton button) async {
      rig.link.press(button, down: true);
      await _pump(const Duration(milliseconds: 900));
      rig.link.press(button, down: false);
      await _pump(const Duration(milliseconds: 30));
    }

    test('is the selected track when the app starts, and follows the '
        'selection once each', () async {
      final fresh = _Rig();
      addTearDown(fresh.close);
      expect(fresh.engine.armedTrackCalls, [0]);

      rig.control
        ..selectTrack(3)
        ..selectTrack(3)
        ..toggleBank();
      expect(told(), [3]);
    });

    test('is none in a foot mode opened from Custom, and the selected track '
        'again on the way back (SEG-292)', () {
      rig.control.setMode(InteractionMode.custom);
      expect(told(), isEmpty);
      rig.control.setMode(InteractionMode.mixer);
      expect(told(), [null]);
      rig.control.exitMode();
      expect(rig.control.state.mode, InteractionMode.custom);
      expect(told(), [0]);
    });

    test('is none in FX or Sessions opened from another foot mode, whatever '
        'opened that one (SEG-292)', () {
      for (final opened in [InteractionMode.fx, InteractionMode.sessions]) {
        rig.control
          ..setMode(InteractionMode.record)
          ..setMode(InteractionMode.custom)
          ..setMode(InteractionMode.mixer);
        told();
        rig.control
          ..setMode(opened)
          ..selectTrack(1)
          ..selectTrack(0);
        expect(told(), isEmpty, reason: opened.name);
      }
    });

    group('by the way there and back (SEG-292):', () {
      const custom = InteractionMode.custom;
      const mixer = InteractionMode.mixer;
      const fx = InteractionMode.fx;
      const sessions = InteractionMode.sessions;
      // The modes opened in turn, how many Exits follow, where that ends, and
      // whether the track is armed there when it all began in Record.
      const routes = [
        ([custom, mixer], 1, custom, true),
        ([custom, mixer, sessions], 1, custom, true),
        ([custom, mixer, fx], 2, custom, true),
        ([custom, mixer, custom], 0, custom, true),
        ([custom, fx], 1, custom, true),
        ([custom, sessions], 1, custom, true),
        ([mixer, fx], 0, fx, false),
        ([mixer, custom], 0, custom, false),
        ([mixer, sessions], 0, sessions, false),
      ];
      const between = ['nothing', 'a new pedal setup', 'a new session'];
      for (final start in [InteractionMode.record, InteractionMode.mute]) {
        for (final (opened, exits, lands, armed) in routes) {
          for (final event in between) {
            final route = [
              start.name,
              for (final mode in opened) mode.name,
              for (var i = 0; i < exits; i++) 'exit',
            ].join(' > ');
            test('$route, with $event in between', () async {
              rig.control.setMode(start);
              opened.forEach(rig.control.setMode);
              if (event == 'a new pedal setup') {
                await rig.control.setPedalSetup(
                  rig.control.state.pedalSetup.withCustom(
                    PedalButton.track1,
                    bank: 0,
                    pair: const ControlGesturePair(press: SelectTrackAction(3)),
                  ),
                );
              } else if (event == 'a new session') {
                // It lands in Record, and the same way starts again there.
                rig.sessions.newSessionStarted();
                expect(rig.control.state.mode, InteractionMode.record);
                opened.forEach(rig.control.setMode);
              }
              // A new pedal setup makes FX leave straight for Custom.
              for (
                var i = 0;
                i < exits && rig.control.state.mode != lands;
                i++
              ) {
                rig.control.exitMode();
              }
              expect(rig.control.state.mode, lands);

              final fromRecord =
                  start == InteractionMode.record || event == 'a new session';
              told();
              rig.control.selectTrack(1);
              expect(told(), armed && fromRecord ? [1] : isEmpty);
            });
          }
        }
      }
    });

    test('stays through Custom and FX reached from Record, and back, by the '
        'pedals as they come', () async {
      await hold(PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.custom);
      await rig.stomp(PedalButton.track1);
      expect(rig.control.state.mode, InteractionMode.fx);
      expect(told(), isEmpty);

      rig.control.selectTrack(1);
      expect(told(), [1]);

      await rig.stomp(PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.custom);
      await hold(PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.record);
      expect(told(), isEmpty);
    });

    test('is none in every other mode, and in Custom and FX reached from '
        'one', () {
      for (final mode in InteractionMode.values) {
        if (const {
          InteractionMode.record,
          InteractionMode.custom,
          InteractionMode.fx,
        }.contains(mode)) {
          continue;
        }
        rig.control.setMode(mode);
        expect(told(), [null], reason: mode.name);
        rig.control
          ..setMode(InteractionMode.fx)
          ..setMode(InteractionMode.custom)
          ..selectTrack(2)
          ..selectTrack(0);
        expect(told(), isEmpty, reason: mode.name);
        rig.control.setMode(InteractionMode.record);
        expect(told(), [0], reason: mode.name);
      }
    });

    test(
      'is none in Mute, so with every recorded track on Armed the input '
      'has its normal sound while they play, and MODE takes it back',
      () async {
        for (final track in [0, 1]) {
          rig.looper.setMonitorThrough(
            channel: track,
            mode: MonitorThrough.armed,
          );
        }
        await rig.stomp(PedalButton.mode);
        expect(rig.control.state.mode, InteractionMode.mute);
        expect(told(), [null]);
        rig.control
          ..selectTrack(1)
          ..selectTrack(0);
        expect(told(), isEmpty);
        for (final track in [0, 1]) {
          expect(rig.looper.state.tracks[track].state, TrackState.playing);
          expect(rig.looper.trackMuted(track), isFalse);
        }
        await rig.stomp(PedalButton.mode);
        expect(rig.control.state.mode, InteractionMode.record);
        expect(told(), [0]);
      },
    );

    test('stays through Sessions opened from Custom reached from Record, and '
        'back', () async {
      rig.control
        ..setMode(InteractionMode.custom)
        ..setMode(InteractionMode.sessions);
      expect(told(), isEmpty);
      // MODE leaves Sessions for the mode that opened it.
      await rig.stomp(PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.custom);
      expect(told(), isEmpty);
      rig.control.selectTrack(1);
      expect(told(), [1]);
    });

    test('Sessions opened from FX reached from Record leaves for Record, '
        'which keeps it', () async {
      rig.control
        ..setMode(InteractionMode.fx)
        ..setMode(InteractionMode.sessions);
      await rig.stomp(PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.record);
      expect(told(), isEmpty);
    });

    test('Sessions opened from Mute, or from Custom not reached from Record, '
        'ends with none', () {
      rig.control.setMode(InteractionMode.mute);
      expect(told(), [null]);
      rig.control
        ..setMode(InteractionMode.sessions)
        ..setMode(InteractionMode.mute)
        ..setMode(InteractionMode.custom)
        ..setMode(InteractionMode.sessions)
        ..setMode(InteractionMode.custom)
        ..selectTrack(1);
      expect(told(), isEmpty);
    });

    test('a changed pedal setup in Custom or FX does not change it', () async {
      for (final mode in [InteractionMode.custom, InteractionMode.fx]) {
        rig.control.setMode(InteractionMode.mute);
        rig.control.setMode(mode);
        told();
        await rig.control.setPedalSetup(
          rig.control.state.pedalSetup.withCustom(
            PedalButton.track1,
            bank: 0,
            pair: ControlGesturePair(
              press: SelectTrackAction(mode == InteractionMode.fx ? 2 : 3),
            ),
          ),
        );
        rig.control.selectTrack(1);
        rig.control.selectTrack(0);
        expect(told(), isEmpty, reason: mode.name);
        rig.control.setMode(InteractionMode.record);
        told();
      }
    });

    test('an external switch reaches FX as the pedals do', () async {
      final external = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(press: ModeAction(InteractionMode.fx)),
          ),
        ),
      );
      addTearDown(external.close);
      await external.control.load();
      await external.poll();
      external.engine.armedTrackCalls.clear();
      for (final value in [0, 255]) {
        external.link.emit(
          CtrlMessage(
            jack: PedalCtrlJack.ctrl1,
            kind: PedalCtrlKind.switchPedal,
            value: value,
          ),
        );
        await _pump(const Duration(milliseconds: 30));
      }
      expect(external.control.state.mode, InteractionMode.fx);
      expect(external.engine.armedTrackCalls, isEmpty);
    });

    test('a restarted engine is told again in FX reached from Record', () {
      rig.control
        ..selectTrack(1)
        ..setMode(InteractionMode.fx);
      told();
      rig.looper
        ..stopEngine()
        ..startEngine(const EngineConfig());
      expect(told(), [1]);
    });

    test('a session loaded in Custom or FX leaves it as it was', () async {
      for (final mode in [InteractionMode.custom, InteractionMode.fx]) {
        rig.control.setMode(mode);
        await rig.looper.applySession(
          const SessionRig(trackMonitorThrough: {0: MonitorThrough.armed}),
        );
        await rig.poll();
        expect(rig.control.state.mode, mode);
        expect(told(), isEmpty, reason: mode.name);
      }
    });

    test('a Stop in Record mode, or in Custom reached from it, marks its mute '
        "as Stop's", () async {
      await rig.stomp(PedalButton.stop);
      expect(rig.engine.stopMutes, [(0, 0)]);
      rig.engine.stopMutes.clear();

      rig.control
        ..setMode(InteractionMode.custom)
        ..selectTrack(1);
      await rig.stomp(PedalButton.stop);
      expect(rig.looper.trackMuted(1), isTrue);
      expect(rig.engine.stopMutes, [(1, 0)]);
    });

    test('a Stop in Custom reached from another mode does not', () async {
      rig.control
        ..setMode(InteractionMode.mute)
        ..setMode(InteractionMode.custom)
        ..selectTrack(1);
      await rig.stomp(PedalButton.stop);
      expect(rig.looper.trackMuted(1), isTrue);
      expect(rig.engine.stopMutes, isEmpty);
    });
  });

  group('Clear all (SEG-294)', () {
    const clearAll = CommandAction(ControlCommand.clearAll);
    late _Rig rig;

    setUp(() async {
      rig = await enter(
        const PedalSetup().withCustom(
          PedalButton.clear,
          bank: 0,
          pair: const ControlGesturePair(press: clearAll),
        ),
      );
      rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
        devicePresent: true,
      );
      await rig.poll();
    });
    tearDown(() => rig.close());

    void empty() => rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
      tracks: [for (var i = 0; i < 8; i++) const TrackSnapshot.empty()],
    );

    test('on an empty rig it does nothing and says nothing', () async {
      empty();
      await rig.poll();
      await rig.stomp(PedalButton.clear);

      expect(rig.engine.cleared, isEmpty);
      expect(rig.refused, isEmpty);
      expect(rig.control.state.clearAllPulse, 0);
      expect(rig.control.state.mode, InteractionMode.custom);
    });

    test('clears a take that began since the last poll', () async {
      empty();
      await rig.poll();
      rig.engine.publish();
      rig.control.clearAll();

      expect(rig.engine.cleared, {0, 1});
      expect(rig.control.state.clearAllPulse, 1);
    });

    test('behind an edit on its way in, it clears once that has landed, for '
        'one Undo', () async {
      rig.engine.commandsAreSettled = false;
      rig.control
        ..clearAll()
        ..clearAll();
      await _pump();
      expect(rig.engine.cleared, isEmpty);
      expect(rig.control.state.clearAllPulse, 0);

      rig.engine.commandsAreSettled = true;
      await rig.poll();
      expect(rig.engine.cleared, {0, 1});
      expect(rig.control.state.clearAllPulse, 1);
      expect(rig.refused, isEmpty);
    });

    test(
      'while the audio starts, the press is kept until it is ready',
      () async {
        rig.looper.stopEngine();
        expect(
          rig.looper.startEngine(
            const EngineConfig(sampleRate: 48000, bufferFrames: 32),
            warmUp: true,
          ),
          EngineResult.ok,
        );
        await rig.poll();
        await rig.stomp(PedalButton.clear);
        expect(rig.engine.cleared, isEmpty);
        expect(rig.refused, isEmpty);

        rig.looper.finishWarmUp();
        rig.looper.setRecordOffset(0);
        await rig.poll();
        expect(rig.engine.cleared, {0, 1});
        expect(rig.control.state.clearAllPulse, 1);
        expect(rig.refused, isEmpty);
      },
    );

    test('from MIDI, a press that waits does not hold up the MIDI control '
        'behind it', () async {
      Future<void> bind(int number, String key) async {
        final owner = Object();
        rig.control.beginMidiEdit(device: 'test-midi', owner: owner);
        final saved = await rig.control.saveMidiMapping(
          MidiMapping(
            id: 'draft',
            source: MidiSource(
              device: 'test-midi',
              kind: ControllerSourceKind.midiCc,
              number: number,
            ),
            behavior: MidiBehavior.momentary,
            controls: [MidiActionControl(key: key)],
          ),
          owner: owner,
          create: true,
        );
        expect(saved.saved, isTrue);
        rig.control.endMidiEdit(owner);
      }

      await bind(21, clearAll.key);
      await bind(22, const SelectTrackAction(2).key);
      rig.engine.commandsAreSettled = false;
      rig.midi
        ..push(21, 127)
        ..push(22, 127);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.cleared, isEmpty);
      expect(rig.control.state.cursor, 2);

      rig.engine.commandsAreSettled = true;
      await rig.poll();
      expect(rig.engine.cleared, {0, 1});
    });

    for (final mode in [
      InteractionMode.custom,
      InteractionMode.record,
      InteractionMode.mute,
    ]) {
      test('while a session opens, ${mode.name} mode keeps the loops and says '
          'why', () async {
        rig.control.setMode(mode);
        rig.persistence.reserveSessionLoad();
        await rig.stomp(PedalButton.clear);

        expect(rig.engine.cleared, isEmpty);
        expect(rig.control.state.clearAllSessionRefusals, 1);
        expect(rig.refused, isEmpty);
        expect(rig.control.state.mode, mode);
      });
    }

    test('a session that opens during the wait keeps its loops', () async {
      rig.engine.commandsAreSettled = false;
      rig.control.clearAll();
      rig.persistence.reserveSessionLoad();
      rig.engine.commandsAreSettled = true;
      await rig.poll();

      expect(rig.engine.cleared, isEmpty);
      expect(rig.control.state.clearAllSessionRefusals, 1);
      expect(rig.refused, isEmpty);
    });

    test('a press the audio will never take says so, in Record mode '
        'too', () async {
      rig.control.setMode(InteractionMode.record);
      rig.engine.commandsAreSettled = false;
      await rig.stomp(PedalButton.clear);
      rig.looper.stopEngine();
      await rig.poll();

      expect(rig.engine.cleared, isEmpty);
      expect(rig.refused, [clearAll]);
    });
  });
}
