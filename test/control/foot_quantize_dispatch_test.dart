import 'dart:async';
import 'dart:io';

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
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/looper/application/audio_tempo_families.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/audio_tempo.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show NativeStorageIo, RequestAdmission, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// Publishes the tracks a test sets up, and the as-played switch.
class _Engine extends FakeAudioEngine {
  new(this.recorded);

  final Set<int> recorded;

  /// Tracks recording their first take.
  final recording = <int>{};
  bool bypassed = false;
  bool syncTempo = true;
  le.EngineResult receipt = le.EngineResult.ok;
  final records = <int>[];

  void publish() => nextSnapshot = nextSnapshot.copyWith(
    loopQuantizeBypass: bypassed,
    syncTempo: syncTempo,
    tracks: [
      for (var channel = 0; channel < 8; channel++)
        if (recorded.contains(channel) || recording.contains(channel))
          TrackSnapshot(
            state: recording.contains(channel)
                ? le.TrackState.recording
                : le.TrackState.playing,
            volume: 1,
            muted: false,
            lengthFrames: recording.contains(channel) ? 0 : 48000,
            undoDepth: 0,
            rms: 0,
            peak: 0,
          )
        else
          const TrackSnapshot.empty(),
    ],
  );

  @override
  RequestAdmission setLoopQuantizeBypass({required bool bypassed}) {
    settingResult = receipt;
    if (receipt.isOk) this.bypassed = bypassed;
    publish();
    return super.setLoopQuantizeBypass(bypassed: bypassed);
  }

  @override
  le.EngineResult record({int channel = 0}) {
    records.add(channel);
    return super.record(channel: channel);
  }
}

class _Rig {
  new({Set<int> recorded = const {0, 1, 4}}) : engine = _Engine({...recorded}) {
    engine.publish();
    looper = LooperRepository(engine: engine, ticker: ticks.stream)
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
    quantize = SettingsOwner(
      log: silentLog,
      repository: looper,
      family: LoopQuantizeFamily(repository: looper, settings: settings),
    );
    control = ControlCubit(
      loopQuantize: quantize,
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

  final _Engine engine;
  final store = FakeKeyValueStore();
  final ticks = StreamController<void>.broadcast();
  final link = FakePedalLink();
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final FxChainPersistence persistence;
  late final PedalRepository pedal;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final SettingsOwner<InheritSnapshot<LoopQuantize>, int?> quantize;
  late final ControlCubit control;

  final _contacts = <PedalButton, Object>{};
  void press(PedalButton button) {
    final contact = Object();
    _contacts[button] = contact;
    control.footQuantizePressed(button, contact);
  }

  void release(PedalButton button) {
    final contact = _contacts.remove(button);
    if (contact != null) control.footQuantizeReleased(button, contact);
  }

  /// Lets the repository poll the published snapshot.
  Future<void> poll() async {
    ticks.add(null);
    await _pump();
  }

  Future<void> close() async {
    await control.close();
    await quantize.close();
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
  const quarter = LoopQuantize(LoopQuantizeNote.quarter);
  const finest = LoopQuantize(LoopQuantizeNote.sixteenthTriplet);

  Future<_Rig> enter({
    Set<int> recorded = const {0, 1, 4},
    Map<int, LoopQuantize> settings = const {},
    bool syncTempo = true,
  }) async {
    final rig = _Rig(recorded: recorded);
    addTearDown(rig.close);
    await rig.quantize.load();
    if (settings.isNotEmpty) {
      await rig.quantize.set(
        InheritSnapshot(
          defaultValue: LoopQuantize.off,
          trackOverrides: settings,
        ),
        address: AudioTempoAddress.track(settings.keys.single),
      );
    }
    rig.engine
      ..syncTempo = syncTempo
      ..publish();
    await rig.poll();
    rig.control.setMode(InteractionMode.quantize);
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

  Set<int> selected(_Rig rig) => rig.control.state.footQuantize.channels;
  LoopQuantize setting(_Rig rig, int channel) =>
      rig.quantize.live.effective(channel);
  LoopQuantizeNote note(_Rig rig, int channel) => setting(rig, channel).note;
  FootQuantizeRefusal? refusal(_Rig rig) =>
      rig.control.state.footQuantizeFailure == 0
      ? null
      : rig.control.state.footQuantizeRefusal;

  test('Undo and Clear step the selection across banks, and a track at the '
      'end stays while the others step', () async {
    final rig = await enter(settings: {0: finest});
    expect(selected(rig), {0});
    await tap(rig, PedalButton.track2);
    await tap(rig, PedalButton.bank);
    await tap(rig, PedalButton.track1);
    expect(selected(rig), {0, 1, 4});
    await tap(rig, PedalButton.clear);
    expect(
      [
        for (final c in [0, 1, 4]) note(rig, c),
      ],
      [
        LoopQuantizeNote.sixteenthTriplet,
        LoopQuantizeNote.quarter,
        LoopQuantizeNote.quarter,
      ],
    );
    await tap(rig, PedalButton.undo);
    await tap(rig, PedalButton.undo);
    expect(
      [
        for (final c in [0, 1, 4]) note(rig, c),
      ],
      [
        LoopQuantizeNote.eighthTriplet,
        LoopQuantizeNote.off,
        LoopQuantizeNote.off,
      ],
    );
    expect(refusal(rig), isNull);
  });

  test('quick presses add up', () async {
    final rig = await enter();
    for (var i = 0; i < 3; i++) {
      rig
        ..press(PedalButton.clear)
        ..release(PedalButton.clear);
    }
    await _pump(const Duration(milliseconds: 50));
    expect(note(rig, 0), LoopQuantizeNote.eighthTriplet);
  });

  test('a held Undo or Clear turns the selection off and keeps the '
      'amount', () async {
    const some = LoopQuantize(LoopQuantizeNote.eighth, amount: 60);
    final rig = await enter(settings: {0: some});
    await hold(rig, PedalButton.clear);
    expect(
      setting(rig, 0),
      const LoopQuantize(LoopQuantizeNote.off, amount: 60),
    );
  });

  test("a pressed track becomes Rec/Play's, selected or not", () async {
    final rig = await enter();
    await tap(rig, PedalButton.track2);
    expect(rig.control.state.cursor, 1);
    await tap(rig, PedalButton.track2);
    expect(selected(rig), {0});
    expect(rig.control.state.cursor, 1);
    await tap(rig, PedalButton.recPlay);
    expect(rig.engine.records, [1]);
  });

  test('an empty track says Rec/Play records there, and its take joins the '
      'selection', () async {
    final rig = await enter();
    await tap(rig, PedalButton.track3);
    expect(refusal(rig), FootQuantizeRefusal.empty);
    expect(selected(rig), {0});
    await tap(rig, PedalButton.recPlay);
    expect(rig.engine.records, [2]);
    rig.engine
      ..recording.add(2)
      ..publish();
    await rig.poll();
    expect(selected(rig), {0, 2});
    // Taken out while it records, it stays out.
    await tap(rig, PedalButton.track3);
    expect(selected(rig), {0});
    await rig.poll();
    expect(selected(rig), {0});
  });

  test('a track taken out while it records stays out when Rec/Play comes '
      'back to it', () async {
    final rig = await enter();
    await tap(rig, PedalButton.track3);
    rig.engine
      ..recording.add(2)
      ..publish();
    await rig.poll();
    expect(selected(rig), {0, 2});
    await tap(rig, PedalButton.track2);
    await tap(rig, PedalButton.track3);
    expect(rig.control.state.cursor, 2);
    expect(selected(rig), {0, 1});
  });

  test('a held Rec/Play plays every track as played and back, its settings '
      'kept', () async {
    final rig = await enter(settings: {0: quarter});
    await hold(rig, PedalButton.recPlay);
    expect(rig.looper.state.loopQuantizeBypass, isTrue);
    expect(rig.engine.records, isEmpty);
    expect(setting(rig, 0), quarter);
    await hold(rig, PedalButton.recPlay);
    expect(rig.looper.state.loopQuantizeBypass, isFalse);
    rig.engine.receipt = le.EngineResult.invalid;
    await hold(rig, PedalButton.recPlay);
    expect(refusal(rig), FootQuantizeRefusal.failed);
  });

  test('with no track selected, a press says so', () async {
    final rig = await enter(recorded: const {1});
    expect(selected(rig), isEmpty);
    await tap(rig, PedalButton.clear);
    expect(refusal(rig), FootQuantizeRefusal.select);
    expect(note(rig, 0), LoopQuantizeNote.off);
  });

  test('with no beat nothing changes, and the band already says '
      'why', () async {
    final rig = await enter(settings: {0: quarter}, syncTempo: false);
    await tap(rig, PedalButton.clear);
    await hold(rig, PedalButton.undo);
    await hold(rig, PedalButton.recPlay);
    rig.control.encoderTurned(1);
    await _pump(const Duration(milliseconds: 30));
    expect(setting(rig, 0), quarter);
    expect(rig.looper.state.loopQuantizeBypass, isFalse);
    expect(refusal(rig), isNull);
  });

  test("the encoder sets the selection's amount in 5% steps, not the master "
      'volume', () async {
    final rig = await enter(settings: {0: quarter});
    rig.control
      ..encoderTurned(-1)
      ..encoderTurned(-2);
    await _pump(const Duration(milliseconds: 30));
    expect(setting(rig, 0).amount, 85);
    rig.control.encoderTurned(9);
    await _pump(const Duration(milliseconds: 30));
    expect(setting(rig, 0).amount, 100);
    // A track set to Off keeps its amount.
    await hold(rig, PedalButton.undo);
    rig.control.encoderTurned(-1);
    await _pump(const Duration(milliseconds: 30));
    expect(setting(rig, 0).amount, 100);
    expect(refusal(rig), FootQuantizeRefusal.off);
  });

  test('Mode leaves, and the settings stay', () async {
    final rig = await enter(settings: {0: quarter});
    await tap(rig, PedalButton.mode);
    expect(rig.control.state.mode, InteractionMode.record);
    expect(setting(rig, 0), quarter);
  });
}
