part of 'control_cubit.dart';

extension _FootTempoControl on ControlCubit {
  bool get _tempoEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.tempo &&
      !_fxPersistence.sessionTransitionActive;

  /// Tap, the click and the count-in act on contact, so a tap is timed by the
  /// foot landing. Clear and Track 4 have a hold, so their press waits for
  /// the release.
  void _onTempoPress(PedalButton button) {
    final role = FootTempoProjection.pedalRoles[button]!;
    if (role.press == FootTempoAction.exit) {
      exitMode();
      return;
    }
    if (!_tempoEditable) return;
    final hold = role.hold;
    if (hold == null) {
      _dispatchTempoAction(role.press);
      return;
    }
    _armGesture(
      _systemGesture(button) ??
          _trackHoldGestures.putIfAbsent(button, _HoldGesture.new),
      cue: button,
      onTap: () => _tempoEditable && _dispatchTempoAction(role.press),
      onHold: () => _tempoEditable && _dispatchTempoAction(hold),
    );
  }

  bool _dispatchTempoAction(FootTempoAction action) {
    switch (action) {
      case FootTempoAction.exit:
        exitMode();
        return true;
      case FootTempoAction.recordPlay:
        return _recAdvance(state.cursor);
      case FootTempoAction.stop:
        return _parkAllAccepted();
      case FootTempoAction.none:
        return false;
      case FootTempoAction.slower:
      case FootTempoAction.faster:
      case FootTempoAction.clear:
      case FootTempoAction.tap:
      case FootTempoAction.nextClick:
      case FootTempoAction.nextCountIn:
      case FootTempoAction.halve:
      case FootTempoAction.double:
        final tempo = _tempo;
        return tempo != null && _changeTempo(tempo, action);
    }
  }

  /// Makes the tempo panel's call for [action], under its rules. The engine
  /// drops a locked tempo command only after it was saved, so the lock is
  /// read first.
  bool _changeTempo(TempoSettings tempo, FootTempoAction action) {
    final projection = projectFootTempo(_looper.state, tempo.state);
    final refusal = projection.refusalOf(action);
    if (refusal != null) {
      _reportTempoRefusal(refusal, clearing: action == FootTempoAction.clear);
      return false;
    }
    final bpm = projection.bpm;
    if (action == FootTempoAction.clear) {
      // While the loops follow the tempo the engine answers, and says why.
      if (bpm <= 0) return false;
      _tempoSteps.reset();
      unawaited(_clearTempo(tempo));
      return true;
    }
    // At a limit, or with no tempo to halve or double, the card says so and
    // a stomp reports nothing more.
    if (!projection.available(action)) return false;
    switch (action) {
      case FootTempoAction.slower:
        unawaited(tempo.setTempo(_tempoSteps.step(bpm, -1)));
      case FootTempoAction.faster:
        unawaited(tempo.setTempo(_tempoSteps.step(bpm, 1)));
      case FootTempoAction.tap:
        _tempoSteps.reset();
        return tempo.tapTempo().isOk;
      case FootTempoAction.halve:
        _tempoSteps.reset();
        unawaited(tempo.setTempo(bpm / 2));
      case FootTempoAction.double:
        _tempoSteps.reset();
        unawaited(tempo.setTempo(bpm * 2));
      // Both step from the value in force when the write runs, so a second
      // quick press moves on from the first. A refused write raises the
      // setting's own notice.
      case FootTempoAction.nextClick:
        unawaited(
          tempo.clickModeOwner.update(
            (live) => nextChoice(kHearClickChoices, live),
          ),
        );
      case FootTempoAction.nextCountIn:
        unawaited(
          tempo.recordStartOwner.update(
            (live) => live.withCountIn(
              nextChoice(kCountInBarOptions, live.countInBars),
            ),
            edit: RecordStartEditKind.countIn,
          ),
        );
      case FootTempoAction.clear:
      case FootTempoAction.recordPlay:
      case FootTempoAction.stop:
      case FootTempoAction.exit:
      case FootTempoAction.none:
        return false;
    }
    return true;
  }

  Future<void> _clearTempo(TempoSettings tempo) async {
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final result = await tempo.clearTempo();
    if (result.isOk ||
        isClosed ||
        !identical(visit, _surfaceVisit) ||
        _looper.sessionRevision != session) {
      return;
    }
    _reportTempoRefusal(switch (result) {
      EngineResult.notReady => FootTempoRefusal.held,
      EngineResult.notRunning => FootTempoRefusal.stopped,
      _ => FootTempoRefusal.failed,
    }, clearing: true);
  }

  void _reportTempoRefusal(
    FootTempoRefusal refusal, {
    required bool clearing,
  }) => emit(
    state.copyWith(
      footTempoFailure: state.footTempoFailure + 1,
      footTempoRefusal: refusal,
      footTempoRefusedClear: clearing,
    ),
  );
}
