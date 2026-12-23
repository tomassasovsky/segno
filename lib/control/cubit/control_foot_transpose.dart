part of 'control_cubit.dart';

extension _FootTransposeControl on ControlCubit {
  bool get _transposeEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.transpose &&
      !_fxPersistence.sessionTransitionActive;

  void _onTransposePress(PedalButton button) {
    final role = FootTransposeProjection.pedalRoles[button]!;
    if (role.press == FootTransposeAction.exit) {
      _dispatchTransposeAction(role.press, role.slot);
      return;
    }
    if (!_transposeEditable) return;
    final hold = role.hold;
    if (hold == null ||
        (role.press == FootTransposeAction.recordPlay &&
            transposeRecordsOnContact(_l, state.cursor))) {
      _dispatchTransposeAction(role.press, role.slot);
      return;
    }
    // Undo and Clear act on the selection: with none they are unavailable
    // (screen 03), so they arm no hold.
    if (role.press != FootTransposeAction.recordPlay &&
        _transposeProjection.selection.channels.isEmpty) {
      return;
    }
    bool dispatch(FootTransposeAction action) =>
        _transposeEditable && _dispatchTransposeAction(action, role.slot);

    _armGesture(
      _systemGesture(button) ??
          _trackHoldGestures.putIfAbsent(button, _HoldGesture.new),
      cue: button,
      onTap: () => dispatch(role.press),
      onHold: () => dispatch(hold),
    );
  }

  FootTransposeProjection get _transposeProjection => _footTransposeActions
      .project(state.footTranspose, bank: state.activeBank);

  bool _dispatchTransposeAction(FootTransposeAction action, int? slot) {
    switch (action) {
      case FootTransposeAction.exit:
        setMode(InteractionMode.record);
      case FootTransposeAction.recordPlay:
        // An overdub on a transposed track is refused by the engine; the
        // repository reports it with its notice, as in every mode.
        return _recAdvance(state.cursor);
      case FootTransposeAction.toggleBypass:
        unawaited(_transposeFromFace(_footTransposeActions.toggleBypass));
      case FootTransposeAction.stop:
        return _parkAllAccepted();
      case FootTransposeAction.toggleTrack:
        _toggleTransposeTrack(slot!);
      case FootTransposeAction.lower:
        unawaited(_stepTransposeSelection(-1));
      case FootTransposeAction.raise:
        unawaited(_stepTransposeSelection(1));
      case FootTransposeAction.reset:
        final channels = _transposeProjection.selection.channels;
        unawaited(
          _transposeFromFace(() => _footTransposeActions.reset(channels)),
        );
      case FootTransposeAction.nextBank:
        browseBank(1 - state.activeBank);
    }
    return true;
  }

  /// Selects the recorded track in visible [slot], or takes it out. An empty
  /// track is unavailable, not a failure: nothing to report.
  void _toggleTransposeTrack(int slot) {
    final projection = _transposeProjection;
    if (!projection.trackAt(slot).available) return;
    final channel = projection.channelAt(slot);
    final channels = projection.selection.channels;
    emit(
      state.copyWith(
        footTranspose: FootTransposeSelection(
          channels: channels.contains(channel)
              ? ({...channels}..remove(channel))
              : {...channels, channel},
        ),
      ),
    );
  }

  /// Steps the selection. With no selection, or at the limit, the pedal says
  /// so itself (screens 03 and 04), and a stomp reports nothing more.
  Future<void> _stepTransposeSelection(int delta) async {
    final projection = _transposeProjection;
    final channels = projection.selection.channels;
    if (channels.isEmpty || projection.atLimit(delta)) return;
    await _transposeFromFace(() => _footTransposeActions.step(channels, delta));
  }

  /// Runs [change] and reports its refusal once, unless the visit it belonged
  /// to ended.
  Future<void> _transposeFromFace(
    Future<FootTransposeRefusal?> Function() change,
  ) async {
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final refusal = await change();
    if (refusal == null ||
        isClosed ||
        !identical(visit, _surfaceVisit) ||
        state.mode != InteractionMode.transpose ||
        _looper.sessionRevision != session) {
      return;
    }
    _reportTransposeRefusal(refusal);
  }

  /// Runs an assigned Transpose step from any mode. A refusal says why, so
  /// an assignment never stomps as nothing.
  Future<bool> _runAssignedTranspose(List<int> channels, int delta) async {
    final session = _looper.sessionRevision;
    final refusal = await _footTransposeActions.step(channels.toSet(), delta);
    if (refusal == null) return true;
    if (!isClosed && _looper.sessionRevision == session) {
      _reportTransposeRefusal(refusal);
    }
    return false;
  }

  void _reportTransposeRefusal(FootTransposeRefusal refusal) => emit(
    state.copyWith(
      footTransposeFailure: state.footTransposeFailure + 1,
      footTransposeRefusal: refusal,
    ),
  );
}
