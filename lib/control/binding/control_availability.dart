import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/control_value_target.dart';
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

/// What a control surface may point at: the live rig's facts and the owned
/// families' read models, shared by MIDI, external controls and catalogues.
/// Create it for each render or intent; it holds only data.
class ControlAvailability {
  const new({
    this.rig = const ControlRig(),
    this.owned = const OwnedValueSnapshots(),
  });

  /// The rig's chains, targets and values, as `ControlCubit` last read them.
  final ControlRig rig;

  /// The owned families' read models; a null field leaves that family out.
  final OwnedValueSnapshots owned;

  /// Every value target on offer, in signal order: the effect parameters,
  /// the Mixer controls, the owned values whose owners are ready, then the
  /// master gain.
  List<ControlValueTarget> get targets => [
    ...rig.paramTargets,
    ...rig.mixValues.keys,
    ...ownedValueTargets.where(owned.resolves),
    const MasterGainTarget(),
  ];

  bool resolves(Object? target) => switch (target) {
    OwnedValueTarget() => owned.resolves(target),
    ControlValueTarget() => rig.valueResolves(target),
    FxBindingTarget() => rig.bindingResolves(target),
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

  double? value(ControlValueTarget target) => switch (target) {
    OwnedValueTarget() => owned.read(target),
    _ => rig.value(target),
  };
}
