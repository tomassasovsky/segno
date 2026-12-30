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

/// Sets the speed and publishes the factor like the callback does.
class _Engine extends FakeAudioEngine {
  new(this.recorded);

  final Set<int> recorded;
  le.SpeedFactor speed = le.SpeedFactor.normal;

  /// Recorded tracks writing an overdub pass.
  final overdubbing = <int>{};
  final speeds = <le.SpeedFactor>[];
  final records = <int>[];
  final _results = <int, le.EngineResult>{};
  var _request = 0;

  /// What the callback's receipt reports for an admitted change.
  le.EngineResult receipt = le.EngineResult.ok;

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    speed: speed,
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (recorded.contains(channel))
          TrackSnapshot(
            state: overdubbing.contains(channel)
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
  RequestAdmission setSpeed(le.SpeedFactor factor) {
    speeds.add(factor);
    final request = ++_request;
    _results[request] = receipt;
    if (receipt.isOk) speed = factor;
    publish();
    return (result: le.EngineResult.ok, request: request);
  }

  @override
  le.EngineResult? readRequestResult(int request) =>
      _results.remove(request) ?? super.readRequestResult(request);

  /// A record at another speed is refused, as the engine refuses it.
  @override
  le.EngineResult record({int channel = 0}) {
    records.add(channel);
    if (speed != le.SpeedFactor.normal) return le.EngineResult.transformed;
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
    control.footSpeedPressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footSpeedReleased(button, contact);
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
  Future<_Rig> enter({Set<int> recorded = const {0, 1, 4}}) async {
    final rig = _Rig(recorded: recorded);
    await rig.poll();
    rig.control.setMode(InteractionMode.speed);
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

  test('the five pedals set their factors on contact (pen 15/01)', () async {
    final rig = await enter();
    try {
      for (final (button, factor) in [
        (PedalButton.track1, SpeedFactor.half),
        (PedalButton.track2, SpeedFactor.twice),
        (PedalButton.track3, SpeedFactor.fourfold),
        (PedalButton.track4, SpeedFactor.eightfold),
        (PedalButton.undo, SpeedFactor.normal),
      ]) {
        await tap(rig, button);
        expect(rig.looper.state.speed, factor, reason: '$button');
      }
      expect(rig.engine.speeds, [
        le.SpeedFactor.half,
        le.SpeedFactor.twice,
        le.SpeedFactor.fourfold,
        le.SpeedFactor.eightfold,
        le.SpeedFactor.normal,
      ]);
      expect(rig.control.state.footSpeedFailure, 0);
    } finally {
      await rig.close();
    }
  });

  test('Exit returns to Tracks and keeps the factor', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track2);
      await tap(rig, PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.record);
      expect(rig.looper.state.speed, SpeedFactor.twice);
      expect(rig.engine.speeds, [le.SpeedFactor.twice]);
    } finally {
      await rig.close();
    }
  });

  test('Clear and Bank are inert', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.clear);
      await tap(rig, PedalButton.bank);
      expect(rig.engine.clearCalls, 0);
      expect(rig.control.state.activeBank, 0);
      expect(rig.engine.speeds, isEmpty);
      expect(rig.control.state.mode, InteractionMode.speed);
    } finally {
      await rig.close();
    }
  });

  test('with nothing recorded the factor pedals do nothing and say nothing '
      '(pen 15/04)', () async {
    final rig = await enter(recorded: const {});
    try {
      await tap(rig, PedalButton.track1);
      await tap(rig, PedalButton.undo);
      expect(rig.engine.speeds, isEmpty);
      expect(rig.control.state.footSpeedFailure, 0);
    } finally {
      await rig.close();
    }
  });

  test('a refused change is reported once', () async {
    final rig = await enter();
    try {
      rig.engine.receipt = le.EngineResult.notReady;
      await tap(rig, PedalButton.track1);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.control.state.footSpeedFailure, 1);
      expect(rig.control.state.footSpeedRefusedEmpty, isFalse);
      expect(rig.looper.state.speed, SpeedFactor.normal);
      rig.engine.receipt = le.EngineResult.ok;
      await tap(rig, PedalButton.track1);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.control.state.footSpeedFailure, 1);
      expect(rig.looper.state.speed, SpeedFactor.half);
    } finally {
      await rig.close();
    }
  });

  test('a change is refused while the power-off dialog is up', () async {
    final rig = await enter();
    try {
      rig.powerOffUp = true;
      await tap(rig, PedalButton.track1);
      rig.control.activateFootSpeedPedal(PedalButton.track2);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.speeds, isEmpty);
      rig.powerOffUp = false;
      await tap(rig, PedalButton.track1);
      expect(rig.engine.speeds, [le.SpeedFactor.half]);
    } finally {
      await rig.close();
    }
  });

  test('Record / Play at another speed is refused with its notice', () async {
    final rig = await enter();
    final refusals = <int>[];
    final subscription = rig.looper.speedRecordRefusals.listen(refusals.add);
    try {
      await tap(rig, PedalButton.track1);
      await tap(rig, PedalButton.recPlay);
      expect(rig.engine.records, [0]);
      expect(refusals, [0]);
    } finally {
      await subscription.cancel();
      await rig.close();
    }
  });

  test('the pedal of the factor in force is lit', () async {
    final rig = await enter();
    try {
      int mask() => rig.link.lastFrame!.onMask;
      expect(mask() & (1 << PedalButton.undo.index), isNonZero);
      expect(mask() & (1 << PedalButton.track1.index), 0);
      await tap(rig, PedalButton.track4);
      expect(mask() & (1 << PedalButton.track4.index), isNonZero);
      expect(mask() & (1 << PedalButton.undo.index), 0);
      expect(mask() & (1 << PedalButton.bank.index), 0);
    } finally {
      await rig.close();
    }
  });

  group('assigned Speed actions reach the same adapter', () {
    const half = CommandAction(ControlCommand.speedHalf);
    const normal = CommandAction(ControlCommand.speedNormal);

    test('a Custom pedal, and a refusal with nothing recorded', () async {
      final rig = _Rig();
      try {
        await rig.poll();
        await rig.control.setPedalSetup(
          const PedalSetup()
              .withCustom(
                PedalButton.undo,
                bank: 0,
                pair: const ControlGesturePair(press: half),
              )
              .withCustom(
                PedalButton.clear,
                bank: 0,
                pair: const ControlGesturePair(press: normal),
              ),
        );
        rig.control.setMode(InteractionMode.custom);
        Future<void> stomp(PedalButton button) async {
          rig.link.press(button, down: true);
          await _pump(const Duration(milliseconds: 50));
          rig.link.press(button, down: false);
          await _pump(const Duration(milliseconds: 30));
          await rig.poll();
        }

        await stomp(PedalButton.undo);
        expect(rig.looper.state.speed, SpeedFactor.half);
        await stomp(PedalButton.clear);
        expect(rig.looper.state.speed, SpeedFactor.normal);
        expect(rig.control.state.footSpeedFailure, 0);
        rig.engine.recorded.clear();
        rig.engine.publish();
        await rig.poll();
        await stomp(PedalButton.undo);
        expect(rig.engine.speeds, [le.SpeedFactor.half, le.SpeedFactor.normal]);
        expect(rig.control.state.footSpeedFailure, 1);
        expect(rig.control.state.footSpeedRefusedEmpty, isTrue);
        // One cause, one notice: the generic assigned refusal stays quiet.
        expect(rig.control.state.assignedActionFailure, 0);
      } finally {
        await rig.close();
      }
    });

    test('a CTRL switch', () async {
      final rig = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(press: half),
          ),
        ),
      );
      try {
        await rig.control.load();
        await rig.poll();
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
        expect(rig.engine.speeds, [le.SpeedFactor.half]);
      } finally {
        await rig.close();
      }
    });

    test('a MIDI action', () async {
      final rig = _Rig();
      try {
        await rig.control.load();
        await rig.poll();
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
            controls: [MidiActionControl(key: half.key)],
          ),
          owner: owner,
          create: true,
        );
        expect(saved.saved, isTrue);
        rig.control.endMidiEdit(owner);
        rig.midi.push(21, 127);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.engine.speeds, [le.SpeedFactor.half]);
      } finally {
        await rig.close();
      }
    });
  });

  test('the Speed commands parse back and list under All tracks', () {
    for (final command in [
      ControlCommand.speedHalf,
      ControlCommand.speedNormal,
      ControlCommand.speedDouble,
      ControlCommand.speedFourfold,
      ControlCommand.speedEightfold,
    ]) {
      final action = CommandAction(command);
      expect(ControlAction.tryParse(action.key), action);
      expect(action.group, ControlActionGroup.allTracks);
      expect(command.speedFactor, isNotNull);
    }
    expect(ControlCommand.stop.speedFactor, isNull);
    expect(
      ControlAction.tryParse('mode:speed'),
      const ModeAction(InteractionMode.speed),
    );
  });
}
