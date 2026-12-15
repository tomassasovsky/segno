import 'dart:async';
import 'dart:io';

import 'package:controller_repository/controller_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/application/owned_value_port.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/tuner/application/tuner_settings.dart';
import 'package:segno_engine/segno_engine.dart' show NativeStorageIo;
import 'package:session_repository/session_repository.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';
import 'instruments_rig.dart';

/// The app's real control cubit over an [InstrumentsRig], with a board on a
/// fake pedal link.
class InstrumentsControl {
  /// Builds the cubit over [rig]; [load] loads it.
  new(InstrumentsRig rig) {
    final settings = SettingsRepository(store: rig.store);
    fade = testFadeSettings();
    pedal = PedalRepository(link);
    controller = ControllerRepository(sources: [ConsoleCtrlSource(pedal)]);
    performance = PerformanceRepository(
      bootId: () => '',
      storageIo: NativeStorageIo.new,
      guards: GuardRegistry(),
      engine: rig.looperEngine,
      exportsRoot: () async => Directory.systemTemp.path,
    );
    cubit = ControlCubit(
      log: silentLog,
      looper: rig.looper,
      pedal: pedal,
      settings: settings,
      performance: performance,
      mixSettings: rig.mix,
      fxPersistence: rig.fx,
      fadeSettings: fade,
      ownedValues: OwnedValuePort(
        looper: rig.looper,
        clickVolume: FakeClickVolumeControl(),
        clickMode: FakeClickModeControl(),
        recordStart: FakeRecordStartControl(),
        decay: FakeDecayControl(),
        oneShot: FakeOneShotControl(),
        recordLength: FakeRecordLengthControl(),
        recordTiming: FakeRecordTimingControl(),
        fade: fade,
        instruments: rig.settings,
      ),
      controller: controller,
      midiDevices: rig.midi,
      instruments: rig.instruments,
      tunerSettings: TunerSettings(settings: settings),
      sessions: SessionControls(),
    );
    link.hello();
  }

  /// The board's link.
  final link = FakePedalLink();

  /// The control cubit.
  late final ControlCubit cubit;

  /// The Fade owner.
  late final FadeSettings fade;

  /// The pedal.
  late final PedalRepository pedal;

  /// The CTRL input.
  late final ControllerRepository controller;

  /// The performance recorder.
  late final PerformanceRepository performance;

  /// Loads the saved setup.
  Future<void> load() => cubit.load();

  /// Moves the switch on [jack]'s [contact].
  void ctrl({
    required bool closed,
    PedalCtrlJack jack = PedalCtrlJack.ctrl1,
    PedalCtrlContact contact = PedalCtrlContact.tip,
  }) => link.emit(
    CtrlMessage(
      jack: jack,
      kind: PedalCtrlKind.switchPedal,
      contact: contact,
      value: closed ? 255 : 0,
    ),
  );

  /// Saves [mapping] as a new mapping of its device.
  Future<MidiMapping> addMapping(MidiMapping mapping) async {
    final owner = Object();
    cubit.beginMidiEdit(device: mapping.source.device, owner: owner);
    await cubit.saveMidiMapping(mapping, owner: owner, create: true);
    cubit.endMidiEdit(owner);
    return cubit.state.midiMappings.mappings.last;
  }

  /// Closes everything it built.
  Future<void> close() async {
    await cubit.close();
    await fade.close();
    await controller.dispose();
    await pedal.dispose();
    performance.dispose();
  }
}
