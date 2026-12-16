import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart'
    show SoundFamily;
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';

/// The rig facts the control rules read: the chains and the Mixer controls.
///
/// [ControlRig] holds them as data for the control pages. `LooperRigReads`
/// reads them from the looper at the moment `ControlCubit` writes, so a
/// controller sweep resolves against what it just wrote. Both answer through
/// the same rules ([RigRules]).
abstract interface class RigReads {
  /// The entries of the chain at [address], or `null` when the rig has no
  /// such chain.
  List<TrackEffect>? chainEntriesAt(FxAddress address);

  /// Whether the Mixer control [target] exists in the rig: its track, lane,
  /// input, pair or output bus is there.
  bool hasMixControl(MixValueTarget target);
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
}

/// What the live rig offers the control surfaces: its effects chains, the
/// targets a binding or a mapping can point at.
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
    this.mixTargets = const [],
    this.instrumentNames = const {},
    this.instrumentNotes = const {},
    this.instrumentParams = const {},
  });

  /// Every chain the rig has, by address, with its entries in processing
  /// order. A Loop address carries its lane; every other address has none.
  ///
  /// The entries are read again when a chain's shape or power changes, not
  /// when a setting moves, so their parameter values are as of the last such
  /// change. Nothing reads them from here: names, pictures, placement and
  /// resolution use only what the entries are.
  final Map<FxAddress, List<TrackEffect>> chains;

  /// Every binding target the rig can offer, in signal order.
  final List<FxBindingTarget> bindingTargets;

  /// Every effect parameter the rig can offer, in signal order.
  final List<FxParamTarget> paramTargets;

  /// Every Mixer control the rig has, in signal order.
  final List<MixValueTarget> mixTargets;

  /// Each instrument's name by its id (#1197), so a binding keyed by an
  /// instrument names it. A removed instrument is absent.
  final Map<String, String> instrumentNames;

  /// The notes each instrument's buttons play by its id: what the action
  /// catalogue offers, in the instruments' order.
  final Map<String, List<int>> instrumentNotes;

  /// Every parameter the instruments' patches have, in their order, with the
  /// family that names it. A parameter's value is not here: moving one
  /// changes nothing a control page offers.
  final Map<InstrumentParamTarget, SoundFamily> instrumentParams;

  /// Whether [action] names something the rig has: an instrument action
  /// needs its instrument, and a key this build cannot read names nothing.
  bool actionResolves(ControlAction action) => switch (action) {
    UnavailableAction() => false,
    InstrumentAction(:final instrument) => instrumentNames.containsKey(
      instrument,
    ),
    _ => true,
  };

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
  bool hasMixControl(MixValueTarget target) => mixTargets.contains(target);

  @override
  List<Object?> get props => [
    chains,
    bindingTargets,
    paramTargets,
    mixTargets,
    instrumentNames,
    instrumentNotes,
    instrumentParams,
  ];
}
