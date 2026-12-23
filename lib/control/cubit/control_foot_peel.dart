part of 'control_cubit.dart';

extension _FootPeelControl on ControlCubit {
  bool get _peelEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.peel &&
      !_fxPersistence.sessionTransitionActive;

  /// Every Peel role fires on contact; there are no holds to arm.
  void _onPeelPress(PedalButton button) {
    final role = FootPeelProjection.pedalRoles[button]!;
    if (role.press == FootPeelAction.exit) {
      _dispatchPeelAction(role.press, role.slot);
      return;
    }
    if (!_peelEditable) return;
    _dispatchPeelAction(role.press, role.slot);
  }

  bool _dispatchPeelAction(FootPeelAction action, int? slot) {
    switch (action) {
      case FootPeelAction.exit:
        exitMode();
      case FootPeelAction.recordPlay:
        return _recAdvance(state.cursor);
      case FootPeelAction.stop:
        return _parkAllAccepted();
      case FootPeelAction.peelTrack:
        peelFootPeelTrack(slot!);
      case FootPeelAction.undo:
        // Read from the engine now: a Peel shows before the next poll.
        final channel = footPeelUndoChannel(_looper.state, state.footPeeled);
        if (channel == null) return false;
        _trace('undo ch=$channel  (peel surface)');
        return _looper.undo(channel: channel).isOk;
      case FootPeelAction.nextBank:
        browseBank(1 - state.activeBank);
      case FootPeelAction.none:
        return false;
    }
    return true;
  }

  /// Peels [channel], and in Peel mode keeps the layer for its Undo. Null when
  /// a layer was removed.
  FootPeelRefusal? _peel(int channel) {
    final refusal = _footPeelActions.peel(channel);
    if (refusal == null && state.mode == InteractionMode.peel) {
      emit(
        state.copyWith(
          footPeeled: [
            ...state.footPeeled,
            (channel: channel, seq: _looper.state.tracks[channel].historySeq),
          ],
        ),
      );
    }
    return refusal;
  }

  /// Reports one refused Peel press with its reason. Peel completes on the
  /// control thread, so the report belongs to the press that caused it.
  void _reportPeelRefusal(FootPeelRefusal refusal) {
    if (isClosed) return;
    emit(
      state.copyWith(
        footPeelFailure: state.footPeelFailure + 1,
        footPeelRefusal: refusal,
      ),
    );
  }
}
