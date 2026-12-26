part of 'control_cubit.dart';

extension _FootLengthControl on ControlCubit {
  bool get _lengthEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode.isLength &&
      !_fxPersistence.sessionTransitionActive;

  FootLengthProjection _lengthProjection() =>
      _footLengthActions.project(bank: state.activeBank, cursor: state.cursor);

  /// The role [button] plays on the current length surface.
  FootLengthPedal _lengthRole(PedalButton button) =>
      FootLengthProjection.rolesFor(state.mode)[button]!;

  /// Multiply / Divide pedals (pen 16). Every role fires on contact except
  /// Undo, which undoes on a release before the hold threshold. Held, it
  /// redoes in Multiply (the Tracks Undo gesture itself) and keeps the first
  /// half in Divide.
  void _onLengthPress(PedalButton button) {
    final role = _lengthRole(button);
    if (role.press == FootLengthAction.exit) {
      _dispatchLengthAction(role.press, role.slot);
      return;
    }
    if (!_lengthEditable) return;
    if (role.hold == FootLengthAction.redo) {
      _armUndo();
      return;
    }
    final hold = role.hold;
    if (hold != null) {
      // The selected track is latched at contact, as the Tracks Undo does,
      // so a selection made during the hold cannot redirect it.
      final channel = state.cursor;
      _armGesture(
        _systemGesture(button)!,
        cue: button,
        onTap: () {
          if (_lengthEditable) _undoLength(channel);
        },
        onHold: () {
          if (_lengthEditable) unawaited(_holdLengthEdit(button, channel));
          return false; // reads as fired once the edit lands
        },
      );
      return;
    }
    _dispatchLengthAction(role.press, role.slot);
  }

  bool _dispatchLengthAction(FootLengthAction action, int? slot) {
    switch (action) {
      case FootLengthAction.exit:
        exitMode();
      case FootLengthAction.recordPlay:
        return _recAdvance(state.cursor);
      case FootLengthAction.undo:
        _undoLength(state.cursor);
      case FootLengthAction.redo:
        _trace('redo ch=${state.cursor}  (length surface)');
        redo(state.cursor);
      case FootLengthAction.stop:
        return _parkAllAccepted();
      case FootLengthAction.nextBank:
        browseBank(1 - state.activeBank);
      case FootLengthAction.selectTrack:
        return _selectLengthChannel(state.activeBank * 4 + slot!);
      case FootLengthAction.doubleTrack:
      case FootLengthAction.firstHalf:
      case FootLengthAction.lastHalf:
        return _editSelectedLength(action, state.cursor);
    }
    return true;
  }

  /// Undoes [channel]'s latest change, as the Tracks Undo tap does.
  void _undoLength(int channel) {
    _trace('undo ch=$channel  (length surface)');
    undo(channel);
  }

  /// Applies the edit [action] makes to the selected [channel]. An empty
  /// track has nothing to double or halve: its edit pedals read "Select a
  /// track" and the stomp is silent.
  bool _editSelectedLength(FootLengthAction action, int channel) {
    final track = _lengthProjection().tracks[channel];
    if (!track.hasContent) return false;
    unawaited(
      _editLengthChannel(channel, FootLengthProjection.editOf(action)!),
    );
    return true;
  }

  /// Runs the edit a hold of [button] makes on [channel], and says the hold
  /// fired only once the edit landed: the engine can still refuse it. Until
  /// then the hold reads as running.
  Future<void> _holdLengthEdit(PedalButton button, int channel) async {
    final edit = FootLengthProjection.editOf(_lengthRole(button).hold!)!;
    _setHoldRunning(button, true);
    try {
      if (await _editLengthChannel(channel, edit)) _noteHoldFired(button);
    } finally {
      _setHoldRunning(button, false);
    }
  }

  /// Selects a recorded track; an empty one is dimmed and silent.
  bool _selectLengthChannel(int channel) {
    if (channel < 0 || channel >= 8) return false;
    if (!_lengthProjection().tracks[channel].hasContent) return false;
    selectTrack(channel);
    return true;
  }

  /// Applies [edit] to the recorded [channel] from the surface. A press
  /// that changes nothing says why, unless the visit it belonged to ended
  /// first. True when the edit landed and that visit is still open.
  Future<bool> _editLengthChannel(int channel, LengthEdit edit) async {
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final refusal = await _footLengthActions.edit(channel, edit);
    if (isClosed || !identical(visit, _surfaceVisit) || !state.mode.isLength) {
      return false;
    }
    if (refusal == null) return true;
    if (refusal != FootLengthRefusal.empty) {
      _reportLengthRefusal(refusal, session);
    }
    return false;
  }

  /// Reports one refused Multiply / Divide with its reason, unless the
  /// Session it was fired in has since been replaced.
  void _reportLengthRefusal(FootLengthRefusal refusal, int session) {
    if (isClosed || _looper.sessionRevision != session) return;
    emit(
      state.copyWith(
        footLengthFailure: state.footLengthFailure + 1,
        footLengthRefusal: refusal,
      ),
    );
  }

  /// An assigned Multiply or Divide (Custom, CTRL, MIDI) on [channel]. A
  /// refusal always says why, in any mode and for an empty track too: the
  /// stomp came from a control away from the track, so silence would read
  /// as a dead pedal.
  Future<bool> _runAssignedLength(int channel, LengthEdit edit) {
    final session = _looper.sessionRevision;
    return _footLengthActions.edit(channel, edit).then((refusal) {
      if (refusal != null) _reportLengthRefusal(refusal, session);
      return refusal == null;
    });
  }
}

/// The length edit each assignable Multiply / Divide operation makes, or
/// null for every other operation.
LengthEdit? _lengthEditOf(TrackOperation operation) => switch (operation) {
  TrackOperation.multiply => LengthEdit.doubled,
  TrackOperation.divideFirstHalf => LengthEdit.firstHalf,
  TrackOperation.divideLastHalf => LengthEdit.lastHalf,
  _ => null,
};
