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
import 'package:segno/control/model/foot_peel.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

/// Peels layers and publishes the depths like the engine does.
class _Engine extends FakeAudioEngine {
  new(this.layers);

  /// Peelable overdub layers per recorded channel; absent = empty track.
  final Map<int, int> layers;
  final peels = <int>[];
  final undos = <int>[];

  /// The history number of each track's peels, oldest first.
  final _peelSeqs = <int, List<int>>{};
  int _seq = 0;

  /// The history steps per recorded channel. A Peel takes a layer and leaves
  /// a step in its place, so only another edit adds one.
  late final Map<int, int> _steps = {...layers};

  /// Files another edit on [channel], as an overdub does.
  void edit(int channel) {
    _steps[channel] = _steps[channel]! + 1;
    layers[channel] = layers[channel]! + 1;
    _peelSeqs.putIfAbsent(channel, () => []).add(++_seq);
    publish();
  }

  final records = <int>[];

  /// Tracks published as overdubbing.
  final overdubbing = <int>{};

  /// Tracks published with a layer still draining.
  final draining = <int>{};

  /// Tracks published waiting for a Count-in launch.
  final launching = <int>{};

  /// A refusal the engine returns instead of peeling.
  le.EngineResult? refuse;

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (layers.containsKey(channel))
          TrackSnapshot(
            state: overdubbing.contains(channel)
                ? le.TrackState.overdubbing
                : le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: 48000,
            undoDepth: _steps[channel]!,
            peelDepth: layers[channel]!,
            historySeq: _peelSeqs[channel]?.lastOrNull ?? 0,
            layerInFlight: draining.contains(channel),
            pendingLaunch: launching.contains(channel)
                ? le.PendingLaunchAction.play
                : null,
            rms: 0,
            peak: 0,
          )
        else
          const TrackSnapshot.empty(),
    ],
  );

  @override
  le.EngineResult peel({int channel = 0}) {
    final refused = refuse;
    if (refused != null) return refused;
    peels.add(channel);
    layers[channel] = layers[channel]! - 1;
    _peelSeqs.putIfAbsent(channel, () => []).add(++_seq);
    publish();
    return le.EngineResult.ok;
  }

  @override
  le.EngineResult undo({int channel = 0}) {
    undos.add(channel);
    layers[channel] = layers[channel]! + 1;
    _peelSeqs[channel]!.removeLast();
    publish();
    return super.undo(channel: channel);
  }

  /// Whether the next [redo] brings back an overdub, not a Peel.
  bool redoesOverdub = false;

  @override
  le.EngineResult redo({int channel = 0}) {
    if (redoesOverdub) {
      edit(channel);
    } else {
      layers[channel] = layers[channel]! - 1;
      _peelSeqs.putIfAbsent(channel, () => []).add(++_seq);
      publish();
    }
    return super.redo(channel: channel);
  }

  @override
  le.EngineResult record({int channel = 0}) {
    records.add(channel);
    return super.record(channel: channel);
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

/// Channel 0 has two layers to peel, 1 has one, 2 is empty, 3 holds only
/// its original, 4 has one.
Map<int, int> _defaultLayers() => {0: 2, 1: 1, 3: 0, 4: 1};

class _Rig {
  new({Map<int, int>? layers, ExternalJackSetup? jack})
    : engine = _Engine(layers ?? _defaultLayers()) {
    engine.publish();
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

  /// The power-off route is up: takes and performance actions are locked.
  bool powerOffUp = false;

  final _contacts = <PedalButton, Object>{};
  void press(PedalButton button) {
    final contact = Object();
    _contacts[button] = contact;
    control.footPeelPressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footPeelReleased(button, contact);
  }

  /// Lets the repository poll the published snapshot.
  Future<void> poll() async {
    ticks.add(null);
    await _pump();
  }

  /// The refusal notices emitted so far, in order.
  final refusals = <FootPeelRefusal>[];
  StreamSubscription<ControlState>? _notices;

  void watchNotices() {
    var count = control.state.footPeelFailure;
    _notices = control.stream.listen((state) {
      if (state.footPeelFailure == count) return;
      count = state.footPeelFailure;
      refusals.add(state.footPeelRefusal);
    });
  }

  bool lit(PedalButton button) =>
      link.lastFrame!.onMask & (1 << button.index) != 0;

  Future<void> close() async {
    unawaited(_notices?.cancel());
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
  Future<_Rig> enter({Map<int, int>? layers}) async {
    final rig = _Rig(layers: layers);
    await rig.poll();
    rig.control.setMode(InteractionMode.peel);
    await _pump();
    rig.watchNotices();
    return rig;
  }

  Future<void> tap(_Rig rig, PedalButton button) async {
    rig.press(button);
    await _pump(const Duration(milliseconds: 50));
    rig.release(button);
    await _pump();
  }

  test('a track pedal peels its track on contact', () async {
    final rig = await enter();
    try {
      expect(rig.looper.state.tracks[0].layers, 3);
      rig.press(PedalButton.track1);
      await _pump();
      expect(rig.engine.peels, [0], reason: 'the peel fires at contact');
      rig.release(PedalButton.track1);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.peels, [0], reason: 'the release adds nothing');
      await rig.poll();
      expect(rig.looper.state.tracks[0].layers, 2);
      expect(rig.refusals, isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('track pedals follow the bank', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.bank);
      expect(rig.control.state.activeBank, 1);
      await tap(rig, PedalButton.track1);
      // Slot 0 of bank B is track 5 (channel 4).
      expect(rig.engine.peels, [4]);
    } finally {
      await rig.close();
    }
  });

  test('a release from a contact admitted before Exit does nothing', () async {
    final rig = await enter();
    try {
      rig.press(PedalButton.track1);
      await _pump();
      rig.control.setMode(InteractionMode.record);
      await _pump();
      rig.control.setMode(InteractionMode.peel);
      await _pump();
      rig.release(PedalButton.track1);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.peels, [0]);
    } finally {
      await rig.close();
    }
  });

  test('a Peel is refused while the power-off dialog is up', () async {
    final rig = await enter();
    try {
      rig.powerOffUp = true;
      await tap(rig, PedalButton.track1);
      rig.control
        ..peelFootPeelTrack(0)
        ..activateFootPeelPedal(PedalButton.track2);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.peels, isEmpty);
      expect(rig.refusals, isEmpty, reason: 'the dialog owns the screen');
      rig.powerOffUp = false;
      await tap(rig, PedalButton.track1);
      expect(rig.engine.peels, [0]);
    } finally {
      await rig.close();
    }
  });

  test('semantic Rec/Play, Stop and Bank do nothing under the power-off '
      'dialog', () async {
    final rig = await enter();
    try {
      final stops = rig.engine.stopTrackCalls;
      final plays = rig.engine.playCalls;
      rig.powerOffUp = true;
      [
        PedalButton.recPlay,
        PedalButton.stop,
        PedalButton.bank,
      ].forEach(rig.control.activateFootPeelPedal);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.records, isEmpty, reason: 'no take starts');
      expect(rig.engine.stopTrackCalls, stops);
      expect(rig.engine.playCalls, plays);
      expect(rig.control.state.activeBank, 0);
      expect(rig.control.state.mode, InteractionMode.peel);
    } finally {
      await rig.close();
    }
  });

  test('a retired input ignores the surface', () async {
    final rig = await enter();
    try {
      rig.control.retireInput();
      rig.control
        ..activateFootPeelPedal(PedalButton.recPlay)
        ..activateFootPeelPedal(PedalButton.track1)
        ..peelFootPeelTrack(0);
      await _pump(const Duration(milliseconds: 30));
      expect(rig.engine.records, isEmpty);
      expect(rig.engine.peelCalls, 0);
      expect(rig.refusals, isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('a Peel is refused while a Session load holds control', () async {
    final rig = await enter();
    try {
      rig.persistence.reserveSessionLoad();
      await tap(rig, PedalButton.track1);
      rig.control.activateFootPeelPedal(PedalButton.track1);
      expect(rig.engine.peels, isEmpty);
      rig.persistence.cancelSessionLoad();
      await tap(rig, PedalButton.track1);
      expect(rig.engine.peels, [0]);
    } finally {
      await rig.close();
    }
  });

  test('a track tile tap is inert in Peel mode', () async {
    final rig = await enter();
    try {
      rig.control.trackPressed(0);
      await _pump();
      expect(rig.engine.peels, isEmpty);
      expect(rig.engine.records, isEmpty);
      expect(rig.refusals, isEmpty);
    } finally {
      await rig.close();
    }
  });

  group('Undo (SEG-157)', () {
    test('brings back the peeled layers, the last one first, whatever is '
        'selected', () async {
      final rig = await enter();
      try {
        rig.control.selectTrack(3);
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.track2);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [1]);
        await tap(rig, PedalButton.undo);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [1, 0, 0]);
        expect(rig.looper.state.tracks[0].layers, 3);
        // Every peeled layer is back: nothing else is undone.
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [1, 0, 0]);
      } finally {
        await rig.close();
      }
    });

    test('leaves a newer edit and a busy track alone', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track1);
        rig.engine.edit(0);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, isEmpty);
        await tap(rig, PedalButton.track2);
        rig.engine
          ..overdubbing.add(1)
          ..publish();
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, isEmpty);
      } finally {
        await rig.close();
      }
    });

    test('reaches the older peel once the last one is back and its track '
        'was overdubbed again', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track2);
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.undo);
        rig.engine.edit(0);
        await rig.poll();
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [0, 1]);
        expect(rig.control.state.footPeeled, isEmpty);
      } finally {
        await rig.close();
      }
    });

    test('brings the layer back after another track is cleared', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track1);
        expect(rig.looper.clear(channel: 4).isOk, isTrue);
        await rig.poll();
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [0]);
      } finally {
        await rig.close();
      }
    });

    test('brings back a layer a Redo peeled again, each time', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.undo);
        for (var i = 0; i < 2; i++) {
          rig.control.redo(0);
          await rig.poll();
          expect(rig.looper.state.tracks[0].layers, 1);
          await tap(rig, PedalButton.undo);
          expect(rig.looper.state.tracks[0].layers, 2);
        }
        // Then the layer peeled before it.
        await tap(rig, PedalButton.undo);
        expect(rig.looper.state.tracks[0].layers, 3);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, hasLength(4));
      } finally {
        await rig.close();
      }
    });

    test('does not take a redone overdub off', () async {
      final rig = await enter();
      try {
        rig.engine.redoesOverdub = true;
        rig.control.redo(0);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, isEmpty);
      } finally {
        await rig.close();
      }
    });

    test('forgets the last visit', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track1);
        rig.control
          ..setMode(InteractionMode.record)
          ..setMode(InteractionMode.peel);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, isEmpty);
      } finally {
        await rig.close();
      }
    });
  });

  test('Undo before a Peel, and Clear, are inert and leave the transport '
      'alone', () async {
    final rig = await enter();
    try {
      final stops = rig.engine.stopTrackCalls;
      await tap(rig, PedalButton.undo);
      await tap(rig, PedalButton.clear);
      expect(rig.engine.undoCalls, 0);
      expect(rig.engine.clearCalls, 0);
      expect(rig.engine.peels, isEmpty);
      expect(rig.engine.records, isEmpty);
      expect(rig.engine.stopTrackCalls, stops);
      expect(rig.refusals, isEmpty);
      expect(rig.control.state.mode, InteractionMode.peel);
      expect(rig.lit(PedalButton.undo), isFalse);
    } finally {
      await rig.close();
    }
  });

  group('a refused press on a recorded track says why', () {
    test('an empty track is silent, as on Fade and Reverse', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track3); // channel 2 is empty
        rig.control.activateFootPeelPedal(PedalButton.track3);
        expect(rig.engine.peelCalls, 0);
        expect(rig.refusals, isEmpty);
      } finally {
        await rig.close();
      }
    });

    test('a track that holds only its original', () async {
      final rig = await enter();
      try {
        await tap(rig, PedalButton.track4); // channel 3
        expect(rig.engine.peelCalls, 0);
        expect(rig.refusals, [FootPeelRefusal.originalOnly]);
        // Peeling the last layer leaves the original; the next press says so.
        await tap(rig, PedalButton.track2); // channel 1, one layer
        await rig.poll();
        await tap(rig, PedalButton.track2);
        expect(rig.engine.peels, [1]);
        expect(rig.refusals, [
          FootPeelRefusal.originalOnly,
          FootPeelRefusal.originalOnly,
        ]);
      } finally {
        await rig.close();
      }
    });

    test('a track that overdubs, drains a layer or waits to launch', () async {
      final rig = await enter();
      try {
        rig.engine
          ..overdubbing.add(0)
          ..draining.add(1)
          ..launching.add(4)
          ..publish();
        await rig.poll();
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.track2);
        await tap(rig, PedalButton.bank);
        await tap(rig, PedalButton.track1);
        expect(rig.engine.peelCalls, 0);
        expect(rig.refusals, [
          FootPeelRefusal.busy,
          FootPeelRefusal.busy,
          FootPeelRefusal.busy,
        ]);
      } finally {
        await rig.close();
      }
    });

    test('an engine refusal', () async {
      final rig = await enter();
      try {
        for (final result in [
          le.EngineResult.notReady,
          le.EngineResult.invalid,
          le.EngineResult.notRunning,
        ]) {
          rig.engine.refuse = result;
          await tap(rig, PedalButton.track1);
        }
        expect(rig.engine.peels, isEmpty);
        expect(rig.refusals, [
          FootPeelRefusal.busy,
          FootPeelRefusal.originalOnly,
          FootPeelRefusal.failed,
        ]);
      } finally {
        await rig.close();
      }
    });
  });

  test('Exit returns to Tracks, keeps the peeled layers, and works while '
      'the surface is locked', () async {
    final rig = await enter();
    try {
      await tap(rig, PedalButton.track1);
      // A Session load locks the surface; Exit still leaves it.
      rig.persistence.reserveSessionLoad();
      rig.link.press(PedalButton.mode, down: true);
      await _pump();
      rig.link.press(PedalButton.mode, down: false);
      await rig.poll();
      expect(rig.control.state.mode, InteractionMode.record);
      expect(rig.engine.peels, [0], reason: 'Exit adds no peel');
      expect(rig.looper.state.tracks[0].layers, 2);
      rig.persistence.cancelSessionLoad();
    } finally {
      await rig.close();
    }
  });

  test('the on-screen Exit leaves while the surface is locked', () async {
    final rig = await enter();
    try {
      rig.persistence.reserveSessionLoad();
      rig.control.activateFootPeelPedal(PedalButton.mode);
      expect(rig.control.state.mode, InteractionMode.record);
      rig.persistence.cancelSessionLoad();
    } finally {
      await rig.close();
    }
  });

  test('the mode toggle returns to Record', () async {
    final rig = await enter();
    try {
      rig.control.toggleMode();
      expect(rig.control.state.mode, InteractionMode.record);
    } finally {
      await rig.close();
    }
  });

  test('Record / Play advances recording on the cursor track', () async {
    final rig = await enter();
    try {
      rig.control.selectTrack(1);
      await tap(rig, PedalButton.recPlay);
      expect(rig.engine.records, [1]);
      expect(rig.engine.peels, isEmpty);
    } finally {
      await rig.close();
    }
  });

  test('a track switch lights only while a press would peel', () async {
    final rig = await enter();
    try {
      await rig.poll();
      expect(rig.lit(PedalButton.track1), isTrue, reason: 'two layers');
      expect(rig.lit(PedalButton.track2), isTrue, reason: 'one layer');
      expect(rig.lit(PedalButton.track3), isFalse, reason: 'empty');
      expect(rig.lit(PedalButton.track4), isFalse, reason: 'original only');
      rig.engine
        ..overdubbing.add(0)
        ..publish();
      await rig.poll();
      expect(rig.lit(PedalButton.track1), isFalse, reason: 'overdubbing');
      await tap(rig, PedalButton.track2);
      await rig.poll();
      expect(rig.lit(PedalButton.track2), isFalse, reason: 'none remain');
    } finally {
      await rig.close();
    }
  });

  group('assigned Peel actions reach the same adapter', () {
    const selected = TrackOperationAction(
      operation: TrackOperation.peel,
      scope: SelectedTrackScope(),
    );
    const fixed = TrackOperationAction(
      operation: TrackOperation.peel,
      scope: FixedTrackScope(4),
    );

    test('All tracks is not offered', () {
      expect(TrackOperation.peel.allowsAllTracks, isFalse);
      expect(
        ControlAction.tryParse(
          const TrackOperationAction(
            operation: TrackOperation.peel,
            scope: AllTracksScope(),
          ).key,
        ),
        isNull,
      );
    });

    test(
      'a Custom pedal: selected and fixed, and a refusal says why',
      () async {
        final rig = _Rig();
        try {
          await rig.poll();
          await rig.control.setPedalSetup(
            const PedalSetup()
                .withCustom(
                  PedalButton.clear,
                  bank: 0,
                  pair: const ControlGesturePair(press: selected),
                )
                .withCustom(
                  PedalButton.undo,
                  bank: 0,
                  pair: const ControlGesturePair(press: fixed),
                ),
          );
          rig.control
            ..selectTrack(1)
            ..setMode(InteractionMode.custom);
          rig.watchNotices();
          Future<void> stomp(PedalButton button) async {
            rig.link.press(button, down: true);
            await _pump(const Duration(milliseconds: 50));
            rig.link.press(button, down: false);
            await _pump(const Duration(milliseconds: 30));
            await rig.poll();
          }

          await stomp(PedalButton.clear);
          await stomp(PedalButton.undo);
          expect(rig.engine.peels, [1, 4]);
          expect(rig.refusals, isEmpty);
          // Both now hold only their original: the next stomp says so.
          await stomp(PedalButton.clear);
          expect(rig.engine.peels, [1, 4]);
          expect(rig.refusals, [FootPeelRefusal.originalOnly]);
          // An assigned Peel on an empty track says so too: the stomp came
          // from elsewhere, so a silent refusal would read as a dead pedal.
          rig.control.selectTrack(2);
          await stomp(PedalButton.clear);
          expect(rig.refusals, [
            FootPeelRefusal.originalOnly,
            FootPeelRefusal.empty,
          ]);
        } finally {
          await rig.close();
        }
      },
    );

    test('a CTRL switch', () async {
      final rig = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(press: fixed),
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
        expect(rig.engine.peels, [4]);
      } finally {
        await rig.close();
      }
    });

    test('a CTRL switch in Peel mode, which its Undo brings back', () async {
      final rig = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(press: fixed),
          ),
        ),
      );
      try {
        await rig.control.load();
        await rig.poll();
        rig.control.setMode(InteractionMode.peel);
        await tap(rig, PedalButton.track1);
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
        expect(rig.engine.peels, [0, 4]);
        await tap(rig, PedalButton.undo);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [4, 0]);
      } finally {
        await rig.close();
      }
    });

    test('a CTRL switch assigned Undo brings the peeled layer back in Peel, '
        'whatever is selected', () async {
      final rig = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(
              press: CommandAction(ControlCommand.undo),
            ),
          ),
        ),
      );
      try {
        await rig.control.load();
        await rig.poll();
        rig.control
          ..setMode(InteractionMode.peel)
          ..selectTrack(3);
        await tap(rig, PedalButton.track1);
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
        expect(rig.engine.undos, [0]);
      } finally {
        await rig.close();
      }
    });

    test('a CTRL switch assigned Redo peels the layer again, which Undo in '
        'Peel brings back', () async {
      final rig = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(
              press: CommandAction(ControlCommand.redo),
            ),
          ),
        ),
      );
      try {
        await rig.control.load();
        await rig.poll();
        rig.control.setMode(InteractionMode.peel);
        await tap(rig, PedalButton.track1);
        await tap(rig, PedalButton.undo);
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
        expect(rig.engine.redoCalls, 1);
        await tap(rig, PedalButton.undo);
        expect(rig.engine.undos, [0, 0]);
      } finally {
        await rig.close();
      }
    });

    test('a CTRL switch is refused while the power-off dialog is up', () async {
      final rig = _Rig(
        jack: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(press: fixed),
          ),
        ),
      );
      try {
        await rig.control.load();
        await rig.poll();
        rig.powerOffUp = true;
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
        expect(rig.engine.peels, isEmpty);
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
            controls: [MidiActionControl(key: fixed.key)],
          ),
          owner: owner,
          create: true,
        );
        expect(saved.saved, isTrue);
        rig.control.endMidiEdit(owner);
        rig.midi.push(21, 127);
        await _pump(const Duration(milliseconds: 30));
        expect(rig.engine.peels, [4]);
      } finally {
        await rig.close();
      }
    });
  });
}
