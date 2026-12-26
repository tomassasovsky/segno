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
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/pedal_lights.dart';
import '../helpers/test_log.dart';

/// A console rig over the in-memory engine: the real repository, persistence
/// and control cubit.
class _Rig {
  new({int inputs = 6, int excluded = 0}) {
    engine.nextSnapshot = engine.nextSnapshot.copyWith(
      isRunning: true,
      devicePresent: true,
      inputChannels: inputs,
      excludedInputMask: excluded,
    );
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

  final engine = FakeAudioEngine();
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
  late final ControlCubit control;

  /// Gives [input] an effect.
  Future<void> effectOn(int input) async {
    expect(
      looper.setMonitorEffects(
        input: input,
        effects: [
          BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive-$input'),
        ],
      ),
      EngineResult.ok,
    );
    expect(await looper.settleFxRecipes(), EngineResult.ok);
  }

  /// FX mode on Inputs, reached as the player does.
  Future<void> openInputs() async {
    control.setMode(InteractionMode.fx);
    await settle();
    await hold(PedalButton.bank);
    expect(control.state.footFx.domain, FootMixerDomain.inputs);
  }

  Future<void> assign(List<PedalBinding> bindings) =>
      control.setGlobalBindings(PedalBindingSet(bindings));

  Future<void> stomp(PedalButton button) => _press(button, 50);

  Future<void> hold(PedalButton button) => _press(button, 850);

  Future<void> _press(PedalButton button, int milliseconds) async {
    // The board says hello every second, or its presses stop counting.
    link
      ..hello()
      ..press(button, down: true);
    await _pump(Duration(milliseconds: milliseconds));
    link.press(button, down: false);
    await _pump(const Duration(milliseconds: 30));
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      ticks.add(null);
      await _pump(const Duration(milliseconds: 10));
    }
  }

  bool on(PedalButton button) => link.lastFrame!.isOn(button);

  bool dim(PedalButton button) => link.lastFrame!.isDim(button);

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

PedalBinding _bind(
  int slot,
  FxBindingTarget target, {
  int bank = 0,
  FxBindingTarget? hold,
}) => PedalBinding(
  key: PedalBindingKey(
    button: PedalBindingKey.trackButtons.elementAt(slot),
    bank: bank,
  ),
  target: target.canonicalString(),
  holdTarget: hold?.canonicalString(),
);

FxChainTarget _chain(int input) =>
    FxChainTarget(FxAddress(stage: FxStage.input, index: input));

/// FX mode's Tracks and Inputs (SEG-298).
void main() {
  late _Rig rig;

  Future<void> start({int inputs = 6, int excluded = 0}) async {
    rig = _Rig(inputs: inputs, excluded: excluded);
    addTearDown(rig.close);
    await rig.control.load();
    await rig.settle();
  }

  test('FX mode opens on Tracks, and a Bank hold switches to Inputs and back '
      'without recording a performance', () async {
    await start();
    await rig.openInputs();
    expect(rig.control.state.performanceToggleRequest, 0);
    await rig.hold(PedalButton.bank);
    expect(rig.control.state.footFx.domain, FootMixerDomain.tracks);
    expect(rig.control.state.performanceToggleRequest, 0);

    await rig.hold(PedalButton.bank);
    rig.control.exitMode();
    rig.control.setMode(InteractionMode.fx);
    expect(rig.control.state.footFx, const FootMixerSelection());

    // Tracks mode still records one.
    rig.control.exitMode();
    await rig.settle();
    await rig.hold(PedalButton.bank);
    expect(rig.control.state.performanceToggleRequest, 1);
  });

  test('Bank pages the inputs four at a time and leaves the bank of tracks '
      'where it is', () async {
    await start();
    rig.control.selectTrack(5);
    await rig.openInputs();
    expect(rig.control.state.activeBank, 1);
    expect(rig.on(PedalButton.bank), isFalse);
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.footFx.page, 1);
    expect(rig.on(PedalButton.bank), isTrue);
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.footFx.page, 0);
    expect(rig.control.state.activeBank, 1);
    expect(rig.control.state.cursor, 5);

    await rig.hold(PedalButton.bank);
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.activeBank, 0);
  });

  test("a press switches its input's effects and saves it; the light is full "
      'while on, dim while off and dark with none', () async {
    await start();
    await rig.effectOn(0);
    await rig.effectOn(5);
    await rig.openInputs();
    expect(rig.on(PedalButton.track1), isTrue);
    expect(rig.link.lastFrame!.isLit(PedalButton.track2), isFalse);

    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(0), isFalse);
    expect(rig.dim(PedalButton.track1), isTrue);
    expect(
      decodeFxChain(await rig.settings.loadMonitorEffects(0)).chainEnabled,
      isFalse,
    );
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(0), isTrue);
    expect(rig.on(PedalButton.track1), isTrue);

    // The second page reaches input 6.
    await rig.stomp(PedalButton.bank);
    await rig.stomp(PedalButton.track2);
    expect(rig.looper.monitorChainEnabled(5), isFalse);
    expect(rig.looper.monitorChainEnabled(0), isTrue);
  });

  test('a press over an input with no effects writes nothing and is not '
      'refused', () async {
    await start();
    await rig.openInputs();
    await rig.stomp(PedalButton.track2);
    expect(rig.looper.monitorChainEnabled(1), isTrue);
    expect(rig.looper.allMonitors(), isEmpty);
    expect(rig.control.state.footFxFailure, 0);
    // Nor does the track under that pedal move.
    expect(rig.looper.trackChainEnabled(1), isTrue);
  });

  test("an assigned pedal keeps its press and its hold in Inputs: bank A's "
      "on the first page, bank B's on the second, none after", () async {
    await start(inputs: 12);
    for (final input in [0, 2, 3, 4, 8]) {
      await rig.effectOn(input);
    }
    await rig.assign([
      _bind(0, _chain(2), hold: _chain(3)),
      _bind(0, _chain(3), bank: 1),
    ]);
    // The bank in view in Tracks does not choose it.
    rig.control.selectTrack(5);
    await rig.openInputs();
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(2), isFalse);
    expect(rig.looper.monitorChainEnabled(0), isTrue);
    await rig.hold(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(3), isFalse);

    await rig.stomp(PedalButton.bank);
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(3), isTrue);
    expect(rig.looper.monitorChainEnabled(4), isTrue);

    await rig.stomp(PedalButton.bank);
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(8), isFalse);
  });

  test('a pedal assigned to its own input does nothing while that input has '
      'no effects, and keeps its hold', () async {
    await start();
    await rig.effectOn(3);
    await rig.assign([
      _bind(0, _chain(0)),
      _bind(1, _chain(1), hold: _chain(3)),
    ]);
    await rig.openInputs();
    await rig.stomp(PedalButton.track1);
    await rig.stomp(PedalButton.track2);
    // The number keys and a tap on the screen.
    rig.control
      ..activateFootFxPedal(PedalButton.track1)
      ..activateFootFxPedal(PedalButton.track2);
    expect(rig.looper.monitorChainEnabled(0), isTrue);
    expect(rig.looper.monitorChainEnabled(1), isTrue);
    expect(rig.control.state.footFxFailure, 0);
    await rig.hold(PedalButton.track2);
    expect(rig.looper.monitorChainEnabled(3), isFalse);
    expect(rig.looper.monitorChainEnabled(1), isTrue);

    await rig.effectOn(0);
    await rig.settle();
    expect(rig.on(PedalButton.track1), isTrue);
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(0), isFalse);
  });

  test('a rig that nearly fills the effects budget keeps all it plays, and '
      'an input that does not fit is refused', () async {
    await start();
    List<TrackEffect> chain(int input, int count) => [
      for (var i = 0; i < count; i++)
        BuiltInEffect(
          type: TrackEffectType.harmonizer,
          slotId: 'harmonizer-$input-$i',
        ),
    ];
    final looper = rig.looper
      ..setMonitorEffects(input: 1, effects: chain(1, 2))
      ..setMonitorChainEnabled(input: 1, enabled: false)
      ..setTrackEffects(
        channel: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive')],
      )
      ..setMonitorThrough(channel: 0, mode: MonitorThrough.recording);
    await looper.settleFxRecipes();
    looper.setMonitorEffects(input: 2, effects: chain(2, 6));
    await looper.settleFxRecipes();
    await rig.settle();
    expect(looper.state.fxHeld, isEmpty);
    expect(looper.monitorThroughHeld(0), isFalse);
    expect(
      looper.fxGrowthNs(
        const {},
        chainSwitches: {const FxAddress(stage: FxStage.input, index: 1): true},
      ),
      greaterThan(looper.fxRoomNs),
    );

    await rig.openInputs();
    await rig.stomp(PedalButton.track2);
    expect(rig.control.state.footFxRefusal, FootFxRefusal.noRoom);
    expect(rig.control.state.footFxFailure, 1);
    expect(looper.monitorChainEnabled(1), isFalse);
    expect(looper.state.fxHeld, isEmpty);
    expect(looper.monitorThroughHeld(0), isFalse);

    // Off and back on: what played before always fits.
    await rig.stomp(PedalButton.track3);
    expect(looper.monitorChainEnabled(2), isFalse);
    await rig.stomp(PedalButton.track3);
    expect(looper.monitorChainEnabled(2), isTrue);
    expect(rig.control.state.footFxFailure, 1);
  });

  test('the page that assigns the pedals shows the bank Inputs uses, Bank '
      'turns it, and closing it goes back', () async {
    await start(inputs: 12);
    await rig.effectOn(4);
    await rig.assign([_bind(0, _chain(4), bank: 1)]);
    await rig.openInputs();
    await rig.stomp(PedalButton.bank);
    final control = rig.control..beginFxAssigning();
    expect(control.state.activeBank, 1);
    expect(control.state.footFx.domain, FootMixerDomain.tracks);
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(4), isFalse);
    await rig.stomp(PedalButton.bank);
    expect(control.state.activeBank, 0);
    // Nothing else may move the page off the bank it edits.
    await rig.hold(PedalButton.bank);
    expect(control.state.footFx.domain, FootMixerDomain.tracks);
    control.endFxAssigning();
    expect(control.state.footFx.domain, FootMixerDomain.inputs);
    expect(control.state.footFx.page, 1);
    expect(control.state.activeBank, 0);

    // A page of inputs past the assignments leaves the bank in view.
    await rig.stomp(PedalButton.bank);
    control.beginFxAssigning();
    expect(control.state.activeBank, 0);
    // Out of FX mode meanwhile, nothing comes back.
    control
      ..setMode(InteractionMode.record)
      ..browseBank(1)
      ..endFxAssigning();
    expect(control.state.activeBank, 1);
    control.setMode(InteractionMode.fx);
    await rig.hold(PedalButton.bank);
    expect(control.state.footFx.domain, FootMixerDomain.inputs);
  });

  test('closing that page after the interface lost inputs goes back to the '
      'last page there is', () async {
    await start(inputs: 12);
    await rig.effectOn(0);
    await rig.openInputs();
    await rig.stomp(PedalButton.bank);
    await rig.stomp(PedalButton.bank);
    expect(rig.control.state.footFx.page, 2);
    rig.control.beginFxAssigning();
    rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
      inputChannels: 2,
    );
    await rig.settle();
    rig.control.endFxAssigning();
    expect(rig.control.state.footFx.domain, FootMixerDomain.inputs);
    expect(rig.control.state.footFx.page, 0);
    await rig.settle();
    expect(rig.on(PedalButton.track1), isTrue);
  });

  test('a linked pair switches as one from either pedal', () async {
    await start();
    await rig.effectOn(0);
    expect(rig.looper.setInputPair(input: 0, paired: true), EngineResult.ok);
    await rig.settle();
    await rig.openInputs();
    expect(rig.on(PedalButton.track1), isTrue);
    expect(rig.on(PedalButton.track2), isTrue);
    await rig.stomp(PedalButton.track2);
    expect(rig.looper.monitorChainEnabled(0), isFalse);
    expect(rig.dim(PedalButton.track1), isTrue);
    expect(rig.dim(PedalButton.track2), isTrue);
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(0), isTrue);
  });

  test("an instrument's effects switch after the inputs", () async {
    await start(inputs: 2);
    expect(
      rig.looper.setInstrumentSources(const [
        LiveSource.instrument(slot: 0, instrument: 'piano', name: 'Piano'),
      ]),
      EngineResult.ok,
    );
    await rig.effectOn(kInstrumentSourceBase);
    await rig.openInputs();
    expect(rig.on(PedalButton.track3), isTrue);
    await rig.stomp(PedalButton.track3);
    expect(rig.looper.monitorChainEnabled(kInstrumentSourceBase), isFalse);
    expect(rig.dim(PedalButton.track3), isTrue);
    expect(
      decodeFxChain(
        await rig.settings.loadMonitorEffects(kInstrumentSourceBase),
      ).chainEnabled,
      isFalse,
    );
  });

  test('a loopback jack is not switched', () async {
    await start(excluded: 1);
    await rig.effectOn(0);
    await rig.openInputs();
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(0), isTrue);
    expect(rig.link.lastFrame!.isLit(PedalButton.track1), isFalse);
  });

  test('unplugging the interface leaves the last page there is, with nothing '
      'to switch', () async {
    await start();
    await rig.effectOn(4);
    await rig.openInputs();
    await rig.stomp(PedalButton.bank);
    expect(rig.on(PedalButton.track1), isTrue);
    rig.engine.nextSnapshot = rig.engine.nextSnapshot.copyWith(
      inputChannels: 0,
    );
    await rig.settle();
    expect(rig.control.state.footFx.page, 0);
    expect(rig.control.state.footFx.domain, FootMixerDomain.inputs);
    expect(rig.link.lastFrame!.isLit(PedalButton.track1), isFalse);
    await rig.stomp(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(4), isTrue);
    expect(rig.control.state.footFxFailure, 0);
  });

  test('the screen: a pedal acts as pressed, Bank pages and its hold '
      'switches', () async {
    await start();
    await rig.effectOn(0);
    rig.control
      ..setMode(InteractionMode.fx)
      ..activateFootFxPedal(PedalButton.bank, hold: true);
    expect(rig.control.state.footFx.domain, FootMixerDomain.inputs);
    expect(rig.control.state.performanceToggleRequest, 0);
    rig.control.activateFootFxPedal(PedalButton.track1);
    expect(rig.looper.monitorChainEnabled(0), isFalse);
    rig.control.activateFootFxPedal(PedalButton.track2);
    expect(rig.looper.trackChainEnabled(1), isTrue);
    rig.control.activateFootFxPedal(PedalButton.bank);
    expect(rig.control.state.footFx.page, 1);
  });
}
