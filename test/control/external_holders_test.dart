import 'dart:async';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';
import '../helpers/test_log.dart';

/// Track 1's chain, which both jacks switch on while held.
const _chain = FxChainTarget(FxAddress(stage: FxStage.track));

/// A jack whose switch turns track 1's chain on while it is down.
final _holdsChain = ExternalJackSetup(
  single: ExternalSwitchSetup(
    controls: ExternalControls(
      activations: const [
        ExternalActivation(target: _chain, condition: ExternalCondition.held),
      ],
    ),
  ),
);

/// A console rig over the in-memory engine with the same switch on CTRL 1
/// and CTRL 2: two holder keys for one target.
class _Rig {
  new() {
    store.values['pedal.setup'] = PedalSetup(
      external: ExternalPedalSetup(
        jacks: {
          PedalCtrlJack.ctrl1: _holdsChain,
          PedalCtrlJack.ctrl2: _holdsChain,
        },
      ),
    ).encode();
    looper = LooperRepository(engine: engine, ticker: ticks.stream)
      ..startEngine(const EngineConfig());
    settings = SettingsRepository(store: store);
    mix = testMixSettings(looper, settings: settings);
    persistence = FxChainPersistence(looper: looper);
    pedal = PedalRepository(link);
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
  late final ControllerRepository controller;
  late final PerformanceRepository performance;
  late final FadeSettings fade;
  late final ControlCubit control;

  /// Puts a Drive on track 1, its chain off, and loads the pedal setup.
  Future<void> start() async {
    expect(
      looper.setTrackEffects(
        channel: 0,
        effects: [BuiltInEffect(type: TrackEffectType.drive, slotId: 'drive')],
        chainEnabled: false,
      ),
      EngineResult.ok,
    );
    expect(await looper.settleFxRecipes(), EngineResult.ok);
    await control.load();
    await settle();
  }

  bool get chainOn => looper.trackChainEnabled(0);

  /// The switch on [jack] goes down ([down]) or up.
  Future<void> contact(PedalCtrlJack jack, {required bool down}) async {
    link.emit(
      CtrlMessage(
        jack: jack,
        kind: PedalCtrlKind.switchPedal,
        value: down ? 255 : 0,
      ),
    );
    await settle();
  }

  /// The pedal on [jack] is unplugged, which retires its switch.
  Future<void> unplug(PedalCtrlJack jack) async {
    link.emit(CtrlMessage(jack: jack, kind: PedalCtrlKind.none, value: 0));
    await settle();
  }

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      ticks.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> close() async {
    await control.close();
    await fade.close();
    await persistence.close();
    await mix.close();
    await controller.dispose();
    await pedal.dispose();
    performance.dispose();
    await looper.dispose();
    await ticks.close();
  }
}

void main() {
  group('two switches that hold the same target', () {
    late _Rig rig;

    setUp(() async {
      rig = _Rig();
      await rig.start();
    });

    tearDown(() => rig.close());

    test('each holds it under its own key', () async {
      await rig.contact(PedalCtrlJack.ctrl1, down: true);
      await rig.contact(PedalCtrlJack.ctrl2, down: true);
      expect(rig.chainOn, isTrue);

      await rig.contact(PedalCtrlJack.ctrl1, down: false);
      expect(rig.chainOn, isTrue, reason: 'CTRL 2 still holds the chain');

      await rig.contact(PedalCtrlJack.ctrl2, down: false);
      expect(rig.chainOn, isFalse);
    });

    test('retiring one leaves the other holding it', () async {
      await rig.contact(PedalCtrlJack.ctrl1, down: true);
      await rig.contact(PedalCtrlJack.ctrl2, down: true);

      await rig.unplug(PedalCtrlJack.ctrl2);
      expect(rig.chainOn, isTrue, reason: 'CTRL 1 still holds the chain');

      await rig.contact(PedalCtrlJack.ctrl1, down: false);
      expect(rig.chainOn, isFalse);
    });
  });
}
