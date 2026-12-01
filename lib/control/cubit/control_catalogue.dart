part of 'control_cubit.dart';

/// Live-rig reads for the control views.
///
/// The views already read this cubit. Binding lists and availability go
/// through these methods, so a view does not read [LooperRepository]. A view
/// names a target with the helpers in `binding_labels.dart` and
/// `expression_catalogue.dart`, over [readAvailability].
extension ControlCatalogue on ControlCubit {
  /// The availability projection for [owned], over this cubit's looper.
  ControlAvailability readAvailability([
    OwnedValueSnapshots owned = const OwnedValueSnapshots(),
  ]) => ControlAvailability(looper: _looper, owned: owned);

  /// Whether [target] still names a value or a binding in the live rig.
  bool resolvesTarget(
    Object? target, {
    OwnedValueSnapshots owned = const OwnedValueSnapshots(),
  }) => readAvailability(owned).resolves(target);

  /// [resolvesTarget] for a mapping key the editor still holds as a string.
  bool resolvesControlKey(
    String key, {
    OwnedValueSnapshots owned = const OwnedValueSnapshots(),
  }) => readAvailability(owned).resolvesKey(key);

  /// Whether [target] resolves and is not locked by a capture in progress.
  bool canAssignTarget(
    Object target, {
    OwnedValueSnapshots owned = const OwnedValueSnapshots(),
  }) => readAvailability(owned).canAssign(target);

  /// The live value of [target], or null when it does not resolve.
  double? targetValue(
    ControlValueTarget target, {
    OwnedValueSnapshots owned = const OwnedValueSnapshots(),
  }) => readAvailability(owned).value(target);

  /// Whether [target] still names something in the live rig.
  bool bindingResolves(FxBindingTarget target) =>
      _looper.bindingResolves(target);

  /// Every binding target the live rig can offer, in signal order.
  List<FxBindingTarget> availableBindingTargets() =>
      _looper.availableBindingTargets();
}
