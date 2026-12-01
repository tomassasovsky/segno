import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';

/// Reads [looper]'s chains, targets and values into a [ControlRig]: every
/// chain `chainEntriesAt` answers for, the binding and parameter targets it
/// offers, each Mixer control's value and the master gain.
ControlRig readControlRig(LooperRepository looper) {
  final buses = looper.state.outputBusCount;
  final mix = looper.mixSettingsSnapshot;
  final chains = <FxAddress, List<TrackEffect>>{
    for (final input in looper.allMonitors().keys)
      FxAddress(stage: FxStage.input, index: input): looper.monitorEffects(
        input,
      ),
    for (final (channel, lane) in looper.allLaneChains().keys)
      FxAddress(stage: FxStage.loop, index: channel, lane: lane): looper
          .laneEffects(channel, lane),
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
    mixValues: {
      for (final target in looper.availableMixValueTargets())
        target: mixValueIn(mix, target),
    },
    masterGain: looper.masterGain,
  );
}
