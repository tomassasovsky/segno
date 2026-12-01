import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// The rig facts the control rules read: the chains, the Mixer controls and
/// their values, and the master gain.
///
/// [ControlRig] holds them as data for the control pages. `LooperRigReads`
/// reads them from the looper at the moment `ControlCubit` writes, so a
/// controller sweep reads back what it just wrote. Both answer through the
/// same rules ([RigRules]).
abstract interface class RigReads {
  /// The entries of the chain at [address], or `null` when the rig has no
  /// such chain.
  List<TrackEffect>? chainEntriesAt(FxAddress address);

  /// Whether the Mixer control [target] exists in the rig: its track, lane,
  /// input, pair or output bus is there.
  bool hasMixControl(MixValueTarget target);

  /// The value the existing Mixer control [target] holds, normalized `0..1`
  /// as a mapping reads it.
  double mixValue(MixValueTarget target);

  /// The master output gain (`0..1`).
  double get masterGain;
}

/// The one set of rules for whether a control target names something the
/// rig has, and what it holds.
extension RigRules on RigReads {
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
  /// gain, names something the rig has. An owned value is not the rig's: its
  /// owner answers for it.
  bool valueResolves(ControlValueTarget target) => switch (target) {
    FxParamTarget() =>
      fxParamSlotIn(chainEntriesAt(target.address), target) != null,
    MixValueTarget() => hasMixControl(target),
    MasterGainTarget() => true,
    OwnedValueTarget() => false,
  };

  /// The value [target] holds (normalized `0..1`, for an effect parameter a
  /// setting of the range the rack shows), or `null` when it does not
  /// resolve or is an owned value.
  double? value(ControlValueTarget target) => switch (target) {
    FxParamTarget(:final param) => switch (fxParamSlotIn(
      chainEntriesAt(target.address),
      target,
    )) {
      final slot? => fxEntryShownSetting(slot.effect, param),
      null => null,
    },
    MixValueTarget() => hasMixControl(target) ? mixValue(target) : null,
    MasterGainTarget() => masterGain,
    OwnedValueTarget() => null,
  };
}

/// What the live rig offers the control surfaces: its effects chains, the
/// targets a binding or a mapping can point at, and the values those hold.
///
/// Plain data. `ControlCubit` reads it from the looper whenever the rig can
/// have changed and keeps it in its state, so a view and the naming helpers
/// read the rig without the repository.
final class ControlRig extends Equatable implements RigReads {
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

  @override
  final double masterGain;

  /// Answers as `LooperRepository.chainEntriesAt` does: a Loop address needs
  /// its lane, and any other stage ignores one.
  @override
  List<TrackEffect>? chainEntriesAt(FxAddress address) {
    if (address.index < 0) return null;
    return chains[address.stage == FxStage.loop
        ? address
        : FxAddress(stage: address.stage, index: address.index)];
  }

  @override
  bool hasMixControl(MixValueTarget target) => mixValues.containsKey(target);

  @override
  double mixValue(MixValueTarget target) => mixValues[target]!;

  @override
  List<Object?> get props => [
    chains,
    bindingTargets,
    paramTargets,
    mixValues,
    masterGain,
  ];
}
