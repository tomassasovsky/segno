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
        return _undoPeel();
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

  /// Brings back the last layer peeled on this visit. Its own track's history
  /// only: a clear on another track since is not this Undo's.
  bool _undoPeel() {
    // Read from the engine now: a Peel shows before the next poll.
    final channel = footPeelUndoChannel(_looper.state, state.footPeeled);
    if (channel == null) return false;
    _trace('undo ch=$channel  (peel surface)');
    if (!_looper.undo(channel: channel, restoresClear: false).isOk) {
      return false;
    }
    _forgetReturnedPeels();
    return true;
  }

  /// Redoes the last undone edit on [channel]. In Peel mode a Redo that peels
  /// a layer again keeps it for Undo, as a Peel does.
  EngineResult _redo(int channel) {
    Track? read() => _looper.state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    final before = state.mode == InteractionMode.peel ? read() : null;
    final result = _looper.redo(channel: channel);
    if (before == null || !result.isOk) return result;
    final after = read();
    // Only a Peel takes a layer off without adding a step to the history.
    if (after != null &&
        after.hasContent &&
        after.layers == before.layers - 1 &&
        after.undoDepth == before.undoDepth) {
      emit(
        state.copyWith(
          footPeeled: [
            ...state.footPeeled,
            (channel: channel, seq: after.historySeq),
          ],
        ),
      );
    }
    return result;
  }

  /// Drops the peeled layers that are back on their tracks, whichever control
  /// brought them back, so a later edit there does not read as a newer edit
  /// than the Peel.
  void _forgetReturnedPeels() {
    final looper = _looper.state;
    emit(
      state.copyWith(
        footPeeled: [
          for (final layer in state.footPeeled)
            if (!footPeelBroughtBack(looper, layer)) layer,
        ],
      ),
    );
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
