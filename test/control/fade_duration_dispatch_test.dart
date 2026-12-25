import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:fake_async/fake_async.dart';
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
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart'
    show EngineSnapshot, NativeStorageIo, RequestAdmission, TrackSnapshot;
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// Records the duration Control asks the engine to fade with.
class _Engine extends FakeAudioEngine {
  final toggles = <(int, double)>[];
  final _results = <int, le.EngineResult>{};

  @override
  RequestAdmission toggleFade({required int channel, required double seconds}) {
    toggles.add((channel, seconds));
    _results[toggles.length] = le.EngineResult.ok;
    return (result: le.EngineResult.ok, request: toggles.length);
  }

  @override
  le.EngineResult? readRequestResult(int request) =>
      _results.remove(request) ?? super.readRequestResult(request);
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
  MidiInputSession get session => const MidiInputSession('fade-test', 1);
  @override
  Map<String, MidiInputSession> get sessions => {session.device: session};
  @override
  Stream<MidiInputMessage> get messages => inputs.stream;
  void push(int value) => inputs.add(
    MidiInputMessage(
      session,
      RawControllerInput(
        kind: ControllerSourceKind.midiCc,
        id: 21,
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

/// A 0.5–30 s endpoint expressed as its whole number of half-second steps.
double _travel(int milliseconds) => (milliseconds - 500) / 29500;

class _Rig {
  new(
    this.clock, {
    required ExternalJackSetup jack,
    FadeUnit unit = FadeUnit.seconds,
  }) {
    store.values['looper.fade_durations'] = jsonEncode(
      FadeDurations(unit: unit).toJson(),
    );
    engine.nextSnapshot = const EngineSnapshot.initial().copyWith(
      tracks: [
        const TrackSnapshot(
          state: le.TrackState.playing,
          volume: 1,
          muted: false,
          lengthFrames: 48000,
          undoDepth: 0,
          rms: 0,
          peak: 0,
        ),
        for (var channel = 1; channel < 8; channel++)
          const TrackSnapshot.empty(),
      ],
    );
    looper = LooperRepository(engine: engine, ticker: const Stream.empty());
    expect(looper.startEngine(const EngineConfig()), EngineResult.ok);
    store.values['pedal.setup'] = const PedalSetup()
        .copyWith(
          external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: jack}),
        )
        .encode();
    settings = SettingsRepository(store: store);
    fade = FadeSettings(
      log: silentLog,
      repository: looper,
      settings: settings,
      blocked: () => false,
      sessionBlocked: () => false,
    );
    unawaited(fade.load());
    midi = _Midi(settings);
    mix = testMixSettings(looper, settings: settings);
    pedal = PedalRepository(link, clock: () => clock.elapsed);
    controller = ControllerRepository(sources: [ConsoleCtrlSource(pedal)]);
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: engine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    persistence = FxChainPersistence(looper: looper);
    cubit = ControlCubit(
      sessions: SessionControls(),
      log: silentLog,
      looper: looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: mix,
      fxPersistence: persistence,
      controller: controller,
      midiDevices: midi,
      midiClock: () => clock.elapsed,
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
    unawaited(cubit.load());
    pump();
  }

  final FakeAsync clock;
  final engine = _Engine();
  final store = FakeKeyValueStore();
  final link = FakePedalLink();
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final FadeSettings fade;
  late final _Midi midi;
  late final MixSettingsCoordinator mix;
  late final PedalRepository pedal;
  late final ControllerRepository controller;
  late final PerformanceRepository performance;
  late final FxChainPersistence persistence;
  late final ControlCubit cubit;

  FadeDurations get live => fade.live;

  /// The stored record, decoded independently of FadeSettings.
  FadeDurations get stored {
    final record = store.values['looper.fade_durations'];
    return record == null
        ? FadeDurations.defaults
        : FadeDurations.fromJson(jsonDecode(record as String));
  }

  void pump() {
    for (var i = 0; i < 20; i++) {
      clock
        ..flushMicrotasks()
        ..elapse(const Duration(milliseconds: 5));
    }
    clock.flushMicrotasks();
  }

  void bind(
    FadeValueTarget target, {
    MidiBehavior behavior = MidiBehavior.momentary,
    MidiProtocol protocol = MidiProtocol.standard,
    double? low,
    double? high,
  }) {
    final owner = Object();
    cubit.beginMidiEdit(device: 'fade-test', owner: owner);
    unawaited(
      cubit
          .saveMidiMapping(
            MidiMapping(
              id: 'draft',
              source: MidiSource(
                device: 'fade-test',
                protocol: protocol,
                kind: ControllerSourceKind.midiCc,
                number: 21,
              ),
              behavior: behavior,
              controls: [
                MidiParameterControl(
                  key: target.canonicalString(),
                  low: low ?? _travel(2000),
                  high: high ?? _travel(10000),
                ),
              ],
            ),
            owner: owner,
            create: true,
          )
          .then((result) {
            expect(result.saved, isTrue);
            cubit.endMidiEdit(owner);
          }),
    );
    pump();
  }

  void cc(int value) {
    midi.push(value);
    pump();
  }

  void ctrl(int value, {PedalCtrlKind kind = PedalCtrlKind.switchPedal}) {
    link.emit(CtrlMessage(jack: PedalCtrlJack.ctrl1, kind: kind, value: value));
    pump();
  }

  void close() {
    unawaited(cubit.close());
    pump();
    unawaited(fade.close());
    unawaited(persistence.close());
    unawaited(controller.dispose());
    unawaited(midi.dispose());
    unawaited(mix.close());
    unawaited(pedal.dispose());
    performance.dispose();
    unawaited(looper.dispose());
    clock.flushMicrotasks();
  }
}

/// A Held-on / Released-off button: 10 s while held, 2 s once released.
ExternalJackSetup _heldButton(FadeValueTarget target) => ExternalJackSetup(
  single: ExternalSwitchSetup(
    controls: ExternalControls(
      parameters: [
        ExternalParameter(
          target: target,
          active: _travel(10000),
          inactive: _travel(2000),
          condition: ExternalValueCondition.heldReleased,
        ),
      ],
    ),
  ),
);

/// A full-sweep expression pedal over one Fade duration.
ExternalJackSetup _expression(FadeValueTarget target) => ExternalJackSetup(
  type: ExternalJackType.expression,
  expression: ExternalExpressionSetup(
    calibration: ExpressionCalibration(heel: 0, toe: 255),
    mappings: [ExpressionMapping(target: target)],
  ),
);

void main() {
  void check(
    String name,
    void Function(_Rig) body, {
    ExternalJackSetup? jack,
    FadeUnit unit = FadeUnit.seconds,
  }) => test(name, () {
    fakeAsync((clock) {
      final rig = _Rig(
        clock,
        jack: jack ?? ExternalJackSetup.empty,
        unit: unit,
      );
      try {
        body(rig);
      } finally {
        rig.close();
      }
    });
  });

  group('Fade duration controller dispatch', () {
    check('a held MIDI CC applies to the next gesture but saves Released', (r) {
      r
        ..bind(const DefaultFadeTarget())
        ..cc(127);
      expect(r.live.defaultMs, 10000);
      expect(r.stored.defaultMs, 2000);
      // The held time is what the next fade uses: tap track 1 on the
      // Fade surface.
      r.cubit.setMode(InteractionMode.fade);
      r.pump();
      final contact = Object();
      r.cubit.footFadePressed(PedalButton.track1, contact);
      r.clock.elapse(const Duration(milliseconds: 50));
      r.cubit.footFadeReleased(PedalButton.track1, contact);
      r.pump();
      expect(r.engine.toggles, [(0, 10.0)]);
      r.cc(0);
      expect((r.live.defaultMs, r.stored.defaultMs), (2000, 2000));
    });

    check('a MIDI CC on an inherited track creates its override', (r) {
      r
        ..bind(const TrackFadeTarget(2))
        ..cc(127);
      expect(r.live.overrides, {2: 10000});
      expect(r.live.defaultMs, 4000);
      expect(r.stored.overrides, {2: 2000});
      r.cc(0);
      expect(r.live.overrides, {2: 2000});
      expect(r.stored, r.live);
    });

    check('a relative detent moves one half-second step', (r) {
      r
        ..bind(
          const TrackFadeTarget(5),
          behavior: MidiBehavior.continuous,
          protocol: MidiProtocol.relative,
        )
        ..cc(1);
      expect(r.live.valueOf(5), 4500);
      r.cc(127);
      expect(r.live.valueOf(5), 4000);
      expect(r.stored.overrides, {5: 4000});
    });

    check('an ordinary edit outranks a held MIDI value and its release', (r) {
      r
        ..bind(const DefaultFadeTarget())
        ..cc(127);
      unawaited(r.fade.setDefault(8000));
      r.pump();
      expect(r.live.defaultMs, 8000);
      r.cc(0);
      expect((r.live.defaultMs, r.stored.defaultMs), (8000, 8000));
    });

    for (final target in const [DefaultFadeTarget(), TrackFadeTarget(3)]) {
      num at(FadeDurations durations) => durations.valueOf(target.channel);

      check(
        'an External held button holds $target and restores Released',
        jack: _heldButton(target),
        (r) {
          r.ctrl(255);
          expect((at(r.live), at(r.stored)), (10000, 2000));
          r.ctrl(0);
          expect((at(r.live), at(r.stored)), (2000, 2000));
        },
      );

      check(
        'an External expression pedal sweeps $target end to end',
        jack: _expression(target),
        (r) {
          // The first reading seeds the position and writes nothing.
          r.ctrl(128, kind: PedalCtrlKind.expression);
          expect(at(r.live), 4000);
          expect(r.stored, FadeDurations(unit: FadeUnit.seconds));
          for (final (raw, milliseconds) in [
            (255, 30000),
            (0, 500),
            (51, 6500),
          ]) {
            r.ctrl(raw, kind: PedalCtrlKind.expression);
            expect(at(r.live), milliseconds);
            expect(at(r.stored), milliseconds);
          }
          if (target.channel case final channel?) {
            expect(r.live.defaultMs, 4000);
            expect(r.live.overrides.keys, [channel]);
          }
        },
      );
    }

    check(
      'in Loops an expression pedal sweeps the six times',
      jack: _expression(const DefaultFadeTarget()),
      unit: FadeUnit.loops,
      (r) {
        r.ctrl(128, kind: PedalCtrlKind.expression);
        for (final (raw, passes) in [
          (255, 8),
          (0, 0.25),
          (51, 0.5),
          (102, 1),
          (153, 2),
          (204, 4),
        ]) {
          r.ctrl(raw, kind: PedalCtrlKind.expression);
          expect(
            (r.live.valueOf(null), r.stored.valueOf(null)),
            (passes, passes),
          );
        }
        expect(r.live.defaultMs, 4000);
      },
    );

    check('in Loops a relative detent moves one time', unit: FadeUnit.loops, (
      r,
    ) {
      r
        ..bind(
          const TrackFadeTarget(5),
          behavior: MidiBehavior.continuous,
          protocol: MidiProtocol.relative,
          low: 0,
          high: 1,
        )
        ..cc(1);
      expect(r.live.valueOf(5), 2);
      r
        ..cc(127)
        ..cc(127);
      expect(r.live.valueOf(5), 0.5);
      expect(r.stored.passOverrides, {5: 0.5});
    });

    // A change of unit reports every track's time, a track's on Default too.
    // It must not come back as that track's own when a control lets go.
    void afterSwitch(_Rig r) {
      unawaited(r.fade.setUnit(FadeUnit.loops));
      r.pump();
      unawaited(r.fade.setDefault(4));
      r.pump();
      expect(r.live.valueOf(0), 4);
    }

    check('after a change of unit and of Default, a momentary MIDI control '
        'on a track lets go to its own Released', (r) {
      r.bind(const TrackFadeTarget(0), low: 0, high: 1);
      afterSwitch(r);
      r.cc(127);
      expect((r.live.valueOf(0), r.stored.valueOf(0)), (8, 0.25));
      r.cc(0);
      expect((r.live.valueOf(0), r.stored.valueOf(0)), (0.25, 0.25));
    });

    check(
      'after a change of unit and of Default, an External held button on a '
      'track lets go to its own Released',
      jack: _heldButton(const TrackFadeTarget(0)),
      (r) {
        afterSwitch(r);
        r.ctrl(255);
        expect((r.live.valueOf(0), r.stored.valueOf(0)), (1, 0.25));
        r.ctrl(0);
        expect((r.live.valueOf(0), r.stored.valueOf(0)), (0.25, 0.25));
      },
    );

    check(
      'a control held through a change of unit and of Default leaves its '
      'track on Default when it lets go',
      jack: _heldButton(const TrackFadeTarget(0)),
      (r) {
        r.ctrl(255);
        afterSwitch(r);
        r.ctrl(0);
        expect(r.live.valueOf(0), 4);
        expect(r.live.passOverrides, isEmpty);
        expect(r.stored.passOverrides, isEmpty);
      },
    );

    for (final midi in [true, false]) {
      check(
        '${midi ? 'a MIDI' : 'an External'} press refused by a change of unit '
        'leaves its track on Default when it lets go',
        jack: midi ? null : _heldButton(const TrackFadeTarget(0)),
        (r) {
          if (midi) r.bind(const TrackFadeTarget(0));
          // The unit changes while the press waits behind it.
          unawaited(r.fade.setUnit(FadeUnit.loops));
          if (midi) {
            r.midi.push(127);
          } else {
            r.link.emit(
              const CtrlMessage(
                jack: PedalCtrlJack.ctrl1,
                kind: PedalCtrlKind.switchPedal,
                value: 255,
              ),
            );
          }
          r.pump();
          expect(r.live.passOverrides, isEmpty);
          unawaited(r.fade.setDefault(4));
          r.pump();
          if (midi) {
            r.cc(0);
          } else {
            r.ctrl(0);
          }
          expect(r.live.passOverrides, isEmpty);
          expect(r.stored.passOverrides, isEmpty);
        },
      );
    }

    check('a mapping saved in Seconds moves the nearest time in Loops, and '
        'its release after a switch writes nothing', (r) {
      r
        ..bind(const DefaultFadeTarget())
        ..cc(127);
      expect(r.live.defaultMs, 10000);
      unawaited(r.fade.setUnit(FadeUnit.loops));
      r.pump();
      expect(r.live.valueOf(null), 1);
      r.cc(0);
      expect((r.live.valueOf(null), r.live.defaultMs), (1, 2000));
      // 10 s of 0.5 to 30 s is a third of the travel: the second of the six
      // steps after the first.
      r.cc(127);
      expect(r.live.valueOf(null), 1);
      r.cc(0);
      expect(r.live.valueOf(null), 0.25);
      expect(r.stored.defaultMs, 2000);
    });
  });
}
