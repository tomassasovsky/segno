import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// What the live rig offers the control surfaces: its effects chains, the
/// targets a binding or a mapping can point at, and the values those hold.
///
/// Plain data. `ControlCubit` reads it from the looper whenever the rig can
/// have changed and keeps it in its state, so a view and the naming helpers
/// read the rig without the repository.
final class ControlRig extends Equatable {
  /// Creates a [ControlRig].
  const new({
    this.chains = const {},
    this.bindingTargets = const [],
    this.paramTargets = const [],
    this.mixValues = const {},
    this.masterGain = 1,
  });

  /// Every chain the rig has, by address, with its entries in processing
  /// order. A Loop address carries its lane; every other address has none.
  final Map<FxAddress, List<TrackEffect>> chains;

  /// Every binding target the rig can offer, in signal order.
  final List<FxBindingTarget> bindingTargets;

  /// Every effect parameter the rig can offer, in signal order.
  final List<FxParamTarget> paramTargets;

  /// Each Mixer control the rig has, in signal order, with the value it holds.
  final Map<MixValueTarget, double> mixValues;

  /// The master output gain (`0..1`).
  final double masterGain;

  /// The entries of the chain at [address], or `null` when the rig has no
  /// such chain. Answers as `LooperRepository.chainEntriesAt` does: a Loop
  /// address needs its lane, and any other stage ignores one.
  List<TrackEffect>? chainEntriesAt(FxAddress address) {
    if (address.index < 0) return null;
    return chains[address.stage == FxStage.loop
        ? address
        : FxAddress(stage: address.stage, index: address.index)];
  }

  /// The rack [rackId] in the chain at [address], or `null` when the chain or
  /// the rack is gone.
  FxChainGroup? rackGroupAt(FxAddress address, String rackId) =>
      fxRackGroupIn(chainEntriesAt(address), rackId);

  /// Whether [target] names a chain, a rack or an effect the rig has.
  bool bindingResolves(FxBindingTarget target) => switch (target) {
    FxChainTarget(:final address) => chainEntriesAt(address) != null,
    FxSlotTarget(:final address, :final slotId) =>
      fxSlotIndexIn(chainEntriesAt(address), slotId) != null,
    FxRackTarget(:final address, :final rackId) =>
      rackGroupAt(address, rackId) != null,
  };

  /// Whether [target], an effect parameter, a Mixer control or the master
  /// gain, names something the rig has. An owned value is not the rig's.
  bool valueResolves(ControlValueTarget target) => switch (target) {
    FxParamTarget() =>
      fxParamSlotIn(chainEntriesAt(target.address), target) != null,
    MixValueTarget() => mixValues.containsKey(target),
    MasterGainTarget() => true,
    OwnedValueTarget() => false,
  };

  /// The value [target] holds, as `LooperRepository.readValueTarget` reads
  /// it, or `null` when it does not resolve or is an owned value.
  double? value(ControlValueTarget target) => switch (target) {
    FxParamTarget(:final param) => switch (fxParamSlotIn(
      chainEntriesAt(target.address),
      target,
    )) {
      final slot? => fxEntryShownSetting(slot.effect, param),
      null => null,
    },
    MixValueTarget() => mixValues[target],
    MasterGainTarget() => masterGain,
    OwnedValueTarget() => null,
  };

  @override
  List<Object?> get props => [
    chains,
    bindingTargets,
    paramTargets,
    mixValues,
    masterGain,
  ];
}
