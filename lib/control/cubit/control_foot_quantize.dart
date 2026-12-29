part of 'control_cubit.dart';

extension _FootQuantizeControl on ControlCubit {
  bool get _quantizeEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.quantize &&
      !_fxPersistence.sessionTransitionActive;

  FootQuantizeProjection get _quantizeProjection =>
      _footQuantizeActions.project(state.footQuantize, bank: state.activeBank);

  void _onQuantizePress(PedalButton button) {
    final role = FootQuantizeProjection.pedalRoles[button]!;
    if (role.press == FootQuantizeAction.exit) {
      _dispatchQuantizeAction(role.press, role.slot);
      return;
    }
    if (!_quantizeEditable) return;
    final hold = role.hold;
    if (hold == null ||
        (role.press == FootQuantizeAction.recordPlay &&
            recordsOnContact(_l, state.cursor))) {
      _dispatchQuantizeAction(role.press, role.slot);
      return;
    }
    // With nothing to change, Undo and Clear say why at once, with no hold.
    if (role.press != FootQuantizeAction.recordPlay &&
        !_quantizeProjection.editable) {
      _refuseQuantizeEdit();
      return;
    }
    bool dispatch(FootQuantizeAction action) =>
        _quantizeEditable && _dispatchQuantizeAction(action, role.slot);

    _armGesture(
      _systemGesture(button) ??
          _trackHoldGestures.putIfAbsent(button, _HoldGesture.new),
      cue: button,
      onTap: () => dispatch(role.press),
      onHold: () => dispatch(hold),
    );
  }

  bool _dispatchQuantizeAction(FootQuantizeAction action, int? slot) {
    switch (action) {
      case FootQuantizeAction.exit:
        exitMode();
      case FootQuantizeAction.recordPlay:
        return _recAdvance(state.cursor);
      case FootQuantizeAction.toggleAsPlayed:
        // With no beat every track is heard as played already; the band says
        // why.
        if (_quantizeProjection.missingBeat != null) return false;
        unawaited(_toggleQuantizeAsPlayed());
      case FootQuantizeAction.stop:
        return _parkAllAccepted();
      case FootQuantizeAction.toggleTrack:
        _toggleQuantizeTrack(slot!);
      case FootQuantizeAction.coarser:
        return _editQuantize((channels) {
          _footQuantizeActions.step(channels, -1);
        });
      case FootQuantizeAction.finer:
        return _editQuantize((channels) {
          _footQuantizeActions.step(channels, 1);
        });
      case FootQuantizeAction.off:
        return _editQuantize(_footQuantizeActions.off);
      case FootQuantizeAction.nextBank:
        browseBank(1 - state.activeBank);
    }
    return true;
  }

  /// Makes the track in visible [slot] the one Rec/Play works on, and selects
  /// it or takes it out. An empty one is only the track to record on.
  void _toggleQuantizeTrack(int slot) {
    final projection = _quantizeProjection;
    final channel = projection.channelAt(slot);
    selectTrack(channel);
    if (!projection.trackAt(slot).available) {
      _reportQuantizeRefusal(FootQuantizeRefusal.empty);
      return;
    }
    final channels = projection.selection.channels;
    emit(
      state.copyWith(
        footQuantize: FootQuantizeSelection(
          channels: channels.contains(channel)
              ? ({...channels}..remove(channel))
              : {...channels, channel},
        ),
      ),
    );
  }

  /// Runs [change] on the selection, or says why there is nothing to change.
  bool _editQuantize(void Function(Set<int> channels) change) {
    final projection = _quantizeProjection;
    if (!projection.editable) {
      _refuseQuantizeEdit();
      return false;
    }
    change(projection.selection.channels);
    return true;
  }

  /// With no beat the band already says why, so only a missing selection is
  /// told.
  void _refuseQuantizeEdit() {
    if (_quantizeProjection.missingBeat != null) return;
    _reportQuantizeRefusal(FootQuantizeRefusal.select);
  }

  /// An encoder turn of [delta] steps: the selected tracks' amount.
  void _turnQuantizeAmount(int delta) {
    if (!_quantizeEditable) return;
    final projection = _quantizeProjection;
    if (projection.editable &&
        projection.selected.every(
          (track) => track.setting.note == LoopQuantizeNote.off,
        )) {
      _reportQuantizeRefusal(FootQuantizeRefusal.off);
      return;
    }
    _editQuantize(
      (channels) => _footQuantizeActions.turnAmount(
        channels,
        delta * FootQuantizeProjection.amountStep,
      ),
    );
  }

  Future<void> _toggleQuantizeAsPlayed() async {
    final visit = _surfaceVisit;
    final taken = await _footQuantizeActions.toggleAsPlayed();
    if (taken || isClosed || !identical(visit, _surfaceVisit)) return;
    _reportQuantizeRefusal(FootQuantizeRefusal.failed);
  }

  void _reportQuantizeRefusal(FootQuantizeRefusal refusal) => emit(
    state.copyWith(
      footQuantizeFailure: state.footQuantizeFailure + 1,
      footQuantizeRefusal: refusal,
    ),
  );

  /// The selection against the tracks of [looper]: a new Session starts with
  /// nothing selected, a track that lost its loop leaves it, and a take
  /// started on Rec/Play's track joins it, so the pedals set the loop being
  /// recorded.
  FootQuantizeSelection _syncedQuantize(LooperState looper, int bank) {
    final session = _looper.sessionRevision;
    final opened = session != _footQuantizeSession;
    _footQuantizeSession = session;
    final cursor = state.cursor;
    final projection = _footQuantizeActions.project(
      opened
          ? const FootQuantizeSelection()
          : FootQuantizeSelection(
              channels: {...state.footQuantize.channels, cursor},
            ),
      bank: bank,
      looper: looper,
    );
    final recording =
        projection.tracks.elementAtOrNull(cursor)?.state ==
        TrackState.recording;
    final started = recording && !_quantizeCursorRecording;
    _quantizeCursorRecording = recording;
    if (opened || started || state.footQuantize.channels.contains(cursor)) {
      return projection.selection;
    }
    return FootQuantizeSelection(
      channels: {...projection.selection.channels}..remove(cursor),
    );
  }
}
