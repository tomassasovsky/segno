part of 'control_cubit.dart';

extension _FootSpeedControl on ControlCubit {
  bool get _speedEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.speed &&
      !_fxPersistence.sessionTransitionActive;

  /// Every Speed role fires on contact; there are no holds to arm.
  void _onSpeedPress(PedalButton button) {
    final role = FootSpeedProjection.pedalRoles[button]!;
    if (role.press == FootSpeedAction.exit) {
      _dispatchSpeedAction(role);
      return;
    }
    if (!_speedEditable) return;
    _dispatchSpeedAction(role);
  }

  bool _dispatchSpeedAction(FootSpeedPedal role) {
    switch (role.press) {
      case FootSpeedAction.exit:
        setMode(InteractionMode.record);
      case FootSpeedAction.recordPlay:
        // A record at another speed is refused by the engine; the
        // repository reports it with its notice, as in every mode.
        return _recAdvance(state.cursor);
      case FootSpeedAction.stop:
        return _parkAllAccepted();
      case FootSpeedAction.setFactor:
        unawaited(_setSpeedFromFace(role.factor!));
      case FootSpeedAction.none:
        return false;
    }
    return true;
  }

  Future<void> _setSpeedFromFace(SpeedFactor factor) async {
    if (!_speedEditable) return;
    // With nothing recorded the factor pedals are unavailable (pen 15/04):
    // the face says so, and a stomp reports nothing more.
    if (!_footSpeedActions.project().recorded) return;
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final result = await _footSpeedActions.set(factor);
    if (result.isOk) return;
    if (isClosed ||
        !identical(visit, _surfaceVisit) ||
        state.mode != InteractionMode.speed ||
        _looper.sessionRevision != session) {
      return;
    }
    _reportSpeedRefusal(empty: false);
  }

  /// Runs an assigned Speed action from any mode. A refusal says why, so an
  /// assignment never stomps as nothing.
  Future<bool> _runAssignedSpeed(SpeedFactor factor) async {
    final session = _looper.sessionRevision;
    final empty = !_footSpeedActions.project().recorded;
    final result = await _footSpeedActions.set(factor);
    if (result.isOk) return true;
    if (!isClosed && _looper.sessionRevision == session) {
      _reportSpeedRefusal(empty: empty);
    }
    return false;
  }

  void _reportSpeedRefusal({required bool empty}) => emit(
    state.copyWith(
      footSpeedFailure: state.footSpeedFailure + 1,
      footSpeedRefusedEmpty: empty,
    ),
  );
}
