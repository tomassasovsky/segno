part of 'control_cubit.dart';

/// Live-rig reads for the control views.
///
/// The views already read this cubit. Naming, binding lists, and availability
/// go through these methods, so a view does not read [LooperRepository].
extension ControlCatalogue on ControlCubit {
  /// The availability projection for [owned], over this cubit's looper.
  ControlAvailability readAvailability(OwnedValueSnapshots owned) =>
      ControlAvailability(looper: _looper, owned: owned);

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

  /// The rack's own name, or null when that rack is gone.
  String? rackName(FxRackTarget target) => fxRackName(_looper, target);

  /// The effect's own name, or null when that slot is gone.
  String? slotName(AppLocalizations l10n, FxSlotTarget target) =>
      fxSlotName(l10n, _looper, target);

  /// What a bound switch says it points at, including a rack's own name.
  String boundTargetLabel(
    AppLocalizations l10n,
    List<String> trackNames,
    FxBindingTarget target,
  ) => switch (target) {
    final FxRackTarget rack => switch (fxRackName(_looper, rack)) {
      final name? => '${fxStageLabel(l10n, trackNames, rack.address)} · $name',
      null => bindingTargetLabel(l10n, trackNames, rack),
    },
    _ => bindingTargetLabel(l10n, trackNames, target),
  };

  /// Destination, group, and control names for a value target.
  ({String destination, String group, String control}) valueTargetName(
    AppLocalizations l10n,
    List<String> trackNames,
    ControlValueTarget target,
  ) => expressionTargetName(l10n, trackNames, _looper, target);

  /// The mapping row's name under its destination.
  String valueRowName(
    AppLocalizations l10n,
    List<String> trackNames,
    ControlValueTarget target,
  ) => expressionRowName(l10n, trackNames, _looper, target);

  /// An activation's name within its destination.
  String activationName(AppLocalizations l10n, FxBindingTarget target) =>
      expressionActivationName(l10n, _looper, target);

  /// The picture a row draws for [target], or null when it has none.
  FxArt? targetArt(Object target) => expressionTargetArt(_looper, target);

  /// Every destination the live rig offers, in reading order.
  List<ExpressionDestination> catalogueDestinations(
    AppLocalizations l10n,
    List<String> trackNames, {
    bool withActivations = false,
    OwnedValueSnapshots owned = const OwnedValueSnapshots(),
  }) => expressionDestinations(
    l10n,
    trackNames,
    _looper,
    withActivations: withActivations,
    owned: owned,
  );
}
