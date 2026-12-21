import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';

/// Reads [looper]'s chains, targets and values into a [ControlRig]: every
/// chain `chainEntriesAt` answers for, the binding and parameter targets it
/// offers, and its Mixer controls; and [instruments]' button notes and
/// parameters.
ControlRig readControlRig(
  LooperRepository looper, {
  InstrumentRepository? instruments,
}) {
  final buses = looper.state.outputBusCount;
  final played = instruments?.workingCopy.instruments ?? const <Instrument>[];
  final families = {
    for (final sound in instruments?.sounds ?? const <InstrumentSound>[])
      sound.id: sound.family,
  };
  final chains = <FxAddress, List<TrackEffect>>{
    for (final input in looper.allMonitors().keys)
      FxAddress(stage: FxStage.input, index: input): looper.monitorEffects(
        input,
      ),
    for (final (channel, lane) in looper.allLaneChains().keys)
      FxAddress(stage: FxStage.loop, index: channel, lane: lane): looper
          .laneEffects(channel, lane),
    // Every track has its Track-stage chain, empty until it is edited, as
    // the repository resolves it.
    for (var track = 0; track < looper.state.tracks.length; track++)
      FxAddress(stage: FxStage.track, index: track): const <TrackEffect>[],
    for (final channel in looper.allTrackChains().keys)
      FxAddress(stage: FxStage.track, index: channel): looper.trackEffects(
        channel,
      ),
    const FxAddress(stage: FxStage.allTracks): looper.allTracksEffects,
    for (var bus = 0; bus < buses; bus++)
      FxAddress(stage: FxStage.output, index: bus): looper.outputEffects(bus),
  };
  return ControlRig(
    chains: chains,
    bindingTargets: looper.availableBindingTargets(),
    paramTargets: looper.availableFxParamTargets(),
    mixTargets: looper.availableMixValueTargets(),
    instrumentNames: {
      for (final source in looper.state.liveSources)
        ?source.instrument: source.name,
    },
    instrumentNotes: {
      for (final instrument in played) instrument.id: instrument.buttonNotes,
    },
    instrumentParams: {
      for (final instrument in played)
        if (instrument.sound case PatchSound(:final id))
          if (families[id] case final family?)
            for (final parameter in instruments!.parametersOf(id))
              InstrumentParamTarget(instrument.id, parameter.key): family,
    },
  );
}

/// The rig facts read from the looper at the moment they are asked for:
/// what `ControlCubit` checks while it writes, so a controller sweep reads
/// back the value it just wrote. The control pages read [ControlRig], which
/// holds no values.
final class LooperRigReads implements RigReads {
  /// Reads the looper's rig as it is now.
  const new(this._looper);

  final LooperRepository _looper;

  @override
  List<TrackEffect>? chainEntriesAt(FxAddress address) =>
      _looper.chainEntriesAt(address);

  @override
  bool hasMixControl(MixValueTarget target) =>
      _looper.availableMixValueTargets().contains(target);

  /// The value [target] holds now (normalized `0..1`, for an effect
  /// parameter a setting of the range the rack shows), or `null` when it does
  /// not resolve or is an owned value.
  double? value(ControlValueTarget target) => switch (target) {
    FxParamTarget(:final param) => switch (fxParamSlotIn(
      chainEntriesAt(target.address),
      target,
    )) {
      final slot? => fxEntryShownSetting(slot.effect, param),
      null => null,
    },
    MixValueTarget() =>
      hasMixControl(target)
          ? switch (_looper.resolveMixTarget(target)) {
              final resolved? => mixValueIn(
                _looper.mixSettingsSnapshot,
                resolved,
              ),
              null => null,
            }
          : null,
    MasterGainTarget() => _looper.masterGain,
    OwnedValueTarget() => null,
  };
}
