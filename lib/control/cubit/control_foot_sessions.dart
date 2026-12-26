part of 'control_cubit.dart';

/// The Sessions face (#1910): every saved session the player keeps on it,
/// four to a page. A press on a track switch shows its session in the
/// readout and a Hold opens it (#1921). Control owns the page, the
/// session shown and the pending Open; the session layer owns the sessions
/// and is reached through the injected functions.
extension _FootSessionsControl on ControlCubit {
  bool get _sessionsEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.sessions;

  FootSessionsProjection _sessionsProjection() {
    final from = (state.sessionCatalogue, state.footSessions);
    final cached = _sessionsProjected;
    if (cached != null && _sessionsProjectedFrom == from) return cached;
    _sessionsProjectedFrom = from;
    return _sessionsProjected = projectFootSessions(from.$1, from.$2);
  }

  /// Entering the mode: on the page that holds the open session, with the
  /// catalogue asked for again, since the copy here is only as new as the
  /// last session action.
  void _enterSessions() {
    final catalogue = state.sessionCatalogue;
    emit(
      state.copyWith(
        footSessions: FootSessionsSelection(
          page: FootSessionsProjection.pageOf(
            footSessionsListed(catalogue),
            catalogue.openId,
          ),
        ),
      ),
    );
    _sessions.command(const RefreshSessionsCommand());
  }

  void _onSessionsPress(PedalButton button) {
    final pedal = _sessionsProjection()[button];
    if (pedal.role == FootSessionsRole.exit) {
      exitMode();
      return;
    }
    if (!_sessionsEditable || !pedal.available) return;
    if (pedal.role == FootSessionsRole.save) {
      // Undo saves on a press and starts a new session on a Hold (#1921), so
      // its press waits for the release. The fill is the one every clearing
      // Hold draws: a new session ends what is playing.
      // Asked again when the gesture settles: an Open asked from another
      // switch while Undo is down takes Undo away, and neither a Save nor a
      // new session may land on a rig that is about to be replaced.
      bool stillAnswers() =>
          _sessionsEditable && _sessionsProjection()[button].available;
      _armGesture(
        _systemGesture(button)!,
        cue: button,
        clears: stillAnswers,
        onTap: () {
          if (stillAnswers()) _dispatchSessionsAction(pedal);
        },
        // No confirming flash: the session layer has not accepted the New
        // session yet, and says so itself if it refuses.
        onHold: () {
          if (!stillAnswers()) return false;
          _newLoopFromFace();
          return true;
        },
      );
      return;
    }
    if (pedal.role == FootSessionsRole.open) {
      final session = pedal.session;
      if (session == null) return;
      // Nothing to open: the press shows the session, and there is no
      // Hold to arm.
      if (!pedal.opens) {
        _previewSession(session.id);
        return;
      }
      // One hold to open at a time. A second switch going down while one
      // is pending is a foot across two switches: neither opens, and the
      // second does not take the readout.
      final pending = _openFill;
      if (pending != null && pending.button != button) {
        _trackHoldGestures[pending.button]?.cancel();
        return;
      }
      final gesture = _trackHoldGestures.putIfAbsent(button, _HoldGesture.new);
      if (gesture._active) return;
      // The session is asked for again when the hold fires: the catalogue
      // can change while the switch is down (entering the face asks for a
      // fresh one), and the switch must still stand for this session.
      FootSessionsPedal? stillThere() {
        if (!_sessionsEditable) return null;
        final now = _sessionsProjection()[button];
        return now.session?.id == session.id ? now : null;
      }

      // The readout shows the session from the moment the switch goes
      // down, so a hold fills under the name of what it is about to open.
      _previewSession(session.id);
      _armGesture(
        gesture,
        cue: button,
        onSettled: () => _endOpenFill(button),
        onHold: () {
          if (!(stillThere()?.opens ?? false)) return false;
          _openSessionFromFace(session.id);
          return true;
        },
      );
      if (gesture._active) {
        _startOpenFill(button, () => stillThere()?.opens ?? false);
      }
      return;
    }
    _dispatchSessionsAction(pedal);
  }

  /// The semantic activation of [button]: its press, or its Hold (Undo's
  /// New session, a track switch's Open).
  void _activateSessionsPedal(PedalButton button, {required bool hold}) {
    if (state.mode != InteractionMode.sessions || isClosed) return;
    final pedal = _sessionsProjection()[button];
    if (pedal.role == FootSessionsRole.exit) {
      exitMode();
      return;
    }
    if (!_sessionsEditable || !pedal.available) return;
    if (hold) {
      if (pedal.role == FootSessionsRole.save) {
        _newLoopFromFace();
      } else if (pedal.role == FootSessionsRole.open && pedal.opens) {
        _openSessionFromFace(pedal.session!.id);
      }
      return;
    }
    _dispatchSessionsAction(pedal);
  }

  /// Starts a new session and closes the face.
  void _newLoopFromFace() {
    _sessions.command(const NewSessionCommand());
    exitMode();
  }

  /// Shows [id]'s preview. Opens nothing.
  void _previewSession(String id) {
    if (state.footSessions.previewId == id) return;
    emit(state.copyWith(footSessions: state.footSessions.previewing(id)));
  }

  /// Asks for the next song of the set, or the one before. False while no set
  /// is played, or while takes are locked.
  bool _stepSong({required bool next}) {
    if (state.sessionCatalogue.setlist == null || _takeLocked()) return false;
    _sessions.setlistCommand(
      next ? const NextSongCommand() : const PreviousSongCommand(),
    );
    return true;
  }

  /// Asks the session layer to open [id], as a song while a set is played, and
  /// waits for the catalogue to say how it went ([_onSessionCatalogue]).
  void _openSessionFromFace(String id) {
    emit(
      state.copyWith(
        footSessions: state.footSessions.opening(
          id,
          state.sessionCatalogue.failureCount,
        ),
      ),
    );
    if (state.sessionCatalogue.setlist == null) {
      _sessions.command(OpenSessionCommand(id));
    } else {
      _sessions.setlistCommand(GoToSongCommand(id));
    }
  }

  /// Starts the left-to-right fill of [button]'s LEDs for its pending Hold
  /// to open (#1921): a frame now and one per [_openFillInterval], each
  /// carrying how far the hold has run, until the gesture settles.
  /// [stillOpens] is asked on every step.
  void _startOpenFill(PedalButton button, bool Function() stillOpens) {
    _openFill = _OpenFill(button: button, fillTime: _longPress);
    _openFillTicker?.cancel();
    _openFillTicker = Timer.periodic(ControlCubit._openFillInterval, (_) {
      // A hold that can no longer open its session (takes locked, the page
      // turned, the session gone) ends here, and its fill with it.
      if (!stillOpens()) {
        _trackHoldGestures[button]?.cancel();
        _endOpenFill(button);
        return;
      }
      _pushProjected();
    });
    _pushProjected();
  }

  /// Ends [button]'s fill: its hold fired, was released or was cancelled.
  void _endOpenFill(PedalButton button) {
    if (_openFill?.button != button) return;
    _openFill = null;
    _openFillTicker?.cancel();
    _openFillTicker = null;
    if (!_closing && !isClosed) _pushProjected();
  }

  /// The held track switches that stand for a session. They read in the
  /// colour of the open session's switch while they are down: it is the
  /// colour a hold fills in, and the one the switch keeps when the hold has
  /// fired, so nothing changes colour between the fill and the Open.
  Set<PedalButton> _sessionsHeld() {
    if (state.mode != InteractionMode.sessions) return const {};
    return {
      for (final pedal in _sessionsProjection().pedals.values)
        if (pedal.role == FootSessionsRole.open &&
            pedal.session != null &&
            _pressedButtons.containsKey(pedal.button))
          pedal.button,
    };
  }

  /// The pending hold to open the frame draws as a fill: its switch and how
  /// far it has run. Only while the switch is down: a release ends the fill
  /// with it.
  ({PedalButton button, int progress})? _sessionsOpenFill() {
    if (state.mode != InteractionMode.sessions) return null;
    final fill = _openFill;
    if (fill == null || !_pressedButtons.containsKey(fill.button)) return null;
    return (
      button: fill.button,
      progress: clearHoldProgress(
        fill.clock.elapsed,
        fill.fillTime,
      ).clamp(0, 254),
    );
  }

  void _dispatchSessionsAction(FootSessionsPedal pedal) {
    switch (pedal.role) {
      case FootSessionsRole.open:
        // A press shows the session. The Open is the switch's Hold.
        final session = pedal.session;
        if (session != null) _previewSession(session.id);
      case FootSessionsRole.save:
        _sessions.command(const SaveSessionCommand());
        exitMode();
      case FootSessionsRole.previousPage:
        _turnSessionsPage(-1);
      case FootSessionsRole.nextPage:
        _turnSessionsPage(1);
      case FootSessionsRole.recordPlay:
        _recAdvance(state.cursor);
      case FootSessionsRole.stop:
        _parkAllAccepted();
      case FootSessionsRole.exit:
        exitMode();
    }
  }

  /// Shows the page [step] after the one in view, wrapping at both ends.
  void _turnSessionsPage(int step) {
    final projection = _sessionsProjection();
    if (projection.pageCount < 2) return;
    emit(
      state.copyWith(
        footSessions: state.footSessions.onPage(
          (projection.page + step) % projection.pageCount,
        ),
      ),
    );
  }

  /// Takes the catalogue the app hands over, and settles an Open asked from
  /// the face: its session being the open one closes the face, and a failed
  /// session action since it was asked gives the switches back.
  void _onSessionCatalogue(FootSessionCatalogue catalogue) {
    if (isClosed || catalogue == state.sessionCatalogue) return;
    var selection = state.footSessions;
    final opening = selection.openingId;
    final opened = opening != null && catalogue.openId == opening;
    if (opened) {
      selection = selection.settled();
    } else if (opening != null &&
        catalogue.failureCount != selection.failuresAtOpen) {
      // The session's own notice says why; its card says which.
      selection = selection.settled(failed: opening);
    }
    emit(state.copyWith(sessionCatalogue: catalogue, footSessions: selection));
    if (state.mode != InteractionMode.sessions) return;
    if (opened) {
      exitMode();
    } else {
      _pushProjected();
    }
  }

  /// The switch lights the Sessions face draws, for the LED frame.
  Map<PedalButton, bool> _sessionsStates() {
    if (state.mode != InteractionMode.sessions) return const {};
    final projection = _sessionsProjection();
    return {
      for (final entry in projection.pedals.entries) entry.key: entry.value.lit,
    };
  }
}
