part of 'control_cubit.dart';

extension _FootReverseControl on ControlCubit {
  /// Whether a track may be turned around now, from any surface.
  bool get _reverseAllowed =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      !_fxPersistence.sessionTransitionActive;

  /// Whether the Reverse pedal face may turn a track around.
  bool get _reverseEditable =>
      _reverseAllowed && state.mode == InteractionMode.reverse;

  /// Every Reverse role fires on contact; there are no holds to arm.
  void _onReversePress(PedalButton button) {
    final role = FootReverseProjection.pedalRoles[button]!;
    if (role.press == FootReverseAction.exit) {
      _dispatchReverseAction(role.press, role.slot);
      return;
    }
    if (!_reverseEditable) return;
    _dispatchReverseAction(role.press, role.slot);
  }

  bool _dispatchReverseAction(FootReverseAction action, int? slot) {
    switch (action) {
      case FootReverseAction.exit:
        setMode(InteractionMode.record);
      case FootReverseAction.recordPlay:
        // A reversed cursor track refuses the overdub; the repository
        // reports it with the record-refusal notice, as in every mode.
        return _recAdvance(state.cursor);
      case FootReverseAction.stop:
        return _parkAllAccepted();
      case FootReverseAction.toggleTrack:
        unawaited(toggleFootReverseTrack(slot!));
      case FootReverseAction.nextBank:
        browseBank(1 - state.activeBank);
      case FootReverseAction.none:
        return false;
    }
    return true;
  }

  /// Reports a refusal once, unless the visit it belonged to ended. A
  /// Reverse from the Mix tab ([anyMode]) reports in every mode.
  void _reportReverseFailure(
    Object visit,
    int session, {
    bool anyMode = false,
  }) {
    if (isClosed ||
        !identical(visit, _surfaceVisit) ||
        !anyMode && state.mode != InteractionMode.reverse ||
        _looper.sessionRevision != session) {
      return;
    }
    emit(
      state.copyWith(
        footReverseFailure: state.footReverseFailure + 1,
        footReverseRefusedEmpty: 0,
      ),
    );
  }
}
