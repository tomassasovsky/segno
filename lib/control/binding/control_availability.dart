import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_value_resolver.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_resolver.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/owned_value_control.dart';

/// A present target can be temporarily locked without losing its identity.
enum ControlEditBlock {
  clickCapture,
  lengthCapture,
  sharedLength,
  timingCapture,
  recordStartCapture,
}

/// Ephemeral read projection shared by MIDI, external controls and catalogues.
/// Create it for each render or intent; it owns no saved or mutable state.
///
/// Its reads go to the live rig each time. The naming helpers take it in
/// place of the looper, so a view names a target without the repository.
class ControlAvailability {
  const new({required this._looper, this.owned = const OwnedValueSnapshots()});

  final LooperRepository _looper;

  /// The owned families' read models; a null field leaves that family out.
  final OwnedValueSnapshots owned;

  List<ControlValueTarget> get targets =>
      _looper.availableValueTargets(owned: owned);

  /// Every binding target the live rig can offer, in signal order.
  List<FxBindingTarget> availableBindingTargets() =>
      _looper.availableBindingTargets();

  /// The entries of the chain at [address], or `null` when the rig has no
  /// such chain.
  List<TrackEffect>? chainEntriesAt(FxAddress address) =>
      _looper.chainEntriesAt(address);

  /// The rack [rackId] in the chain at [address], or `null` when the chain or
  /// the rack is gone.
  FxChainGroup? rackGroupAt(FxAddress address, String rackId) =>
      _looper.rackGroupAt(address, rackId);

  bool resolves(Object? target) => switch (target) {
    ControlValueTarget() => _looper.valueTargetResolves(target, owned: owned),
    FxBindingTarget() => _looper.bindingResolves(target),
    _ => false,
  };

  bool resolvesKey(String key) => resolves(
    ControlValueTarget.tryParse(key) ?? FxBindingTarget.tryParse(key),
  );

  ControlEditBlock? blockedBy(Object? target) => switch (target) {
    ClickModeValueTarget() when owned.clickModeSnapshot?.canEdit == false =>
      ControlEditBlock.clickCapture,
    CountInValueTarget() when owned.recordStartSnapshot?.canEdit == false =>
      ControlEditBlock.recordStartCapture,
    RecordLengthValueTarget(:final address)
        when owned.recordLengthSnapshot?.canEdit(address) == false =>
      owned.recordLengthSnapshot!.captureLocked
          ? ControlEditBlock.lengthCapture
          : ControlEditBlock.sharedLength,
    RecordTimingValueTarget(:final address)
        when owned.recordTimingSnapshot?.canEdit(address) == false =>
      ControlEditBlock.timingCapture,
    _ => null,
  };

  bool canAssign(Object target) =>
      resolves(target) && blockedBy(target) == null;

  double? value(ControlValueTarget target) =>
      _looper.readValueTarget(target, owned: owned);
}
