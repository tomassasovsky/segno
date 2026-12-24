part of 'control_cubit.dart';

/// The Backing face (SEG-60) and the backing commands a control can be
/// assigned. Control owns the page in view; the backing player owns the
/// files, the selection and the transport.
extension _FootBackingControl on ControlCubit {
  FootBackingProjection _projectBacking() => FootBackingProjection(
    _backing?.state ?? const BackingState(),
    page: state.footBackingPage,
  );

  bool get _backingEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.backing &&
      !_fxPersistence.sessionTransitionActive;

  void _enterBacking() {
    final backing = _backing?.state;
    emit(
      state
          .entering(InteractionMode.backing)
          .copyWith(
            footBackingPage: backing == null
                ? 0
                : FootBackingProjection.pageOfSelection(backing),
          ),
    );
  }

  /// A press acts on contact, but where the pedal also has a Hold: then it
  /// waits for the release, and a Hold takes its place.
  void _onBackingPress(PedalButton button) {
    if (!_backingEditable || !_projectBacking().holdable(button)) {
      _dispatchBacking(button);
      return;
    }
    _armGesture(
      _systemGesture(button) ??
          _trackHoldGestures.putIfAbsent(button, _HoldGesture.new),
      cue: button,
      onTap: () => _dispatchBacking(button),
      onHold: () => _dispatchBacking(button, hold: true),
    );
  }

  bool _dispatchBacking(PedalButton button, {bool hold = false}) {
    if (button == PedalButton.mode) {
      exitMode();
      return true;
    }
    if (!_backingEditable) return false;
    final projection = _projectBacking();
    final commands = FootBackingProjection.commandsOf(button);
    if (hold ? commands.hold : commands.press case final command?) {
      return _runBacking(command);
    }
    if (hold || !projection.pressable(button)) return false;
    if (projection.itemOf(button) case final item?) {
      _backing?.select(item.digest);
      return true;
    }
    emit(
      state.copyWith(
        footBackingPage: (projection.page + 1) % projection.pageCount,
      ),
    );
    return true;
  }

  /// Runs one backing [command], from the face or from an assigned control.
  /// False when there is nothing for it to act on.
  bool _runBacking(ControlCommand command) {
    final backing = _backing;
    if (backing == null ||
        _takeLocked() ||
        // A press would cut off the file the session is loading.
        _fxPersistence.sessionTransitionActive) {
      return false;
    }
    final projection = _projectBacking();
    if (!projection.can(command)) return false;
    switch (command) {
      case ControlCommand.backingPlay:
        unawaited(_playBacking(backing));
      case ControlCommand.backingStop:
        backing.stop();
      case ControlCommand.backingPrevious:
        _selectBacking(backing, projection.neighbour(-1)!);
      case ControlCommand.backingNext:
        _selectBacking(backing, projection.neighbour(1)!);
      case ControlCommand.backingRewind:
        final to =
            backing.state.player.positionTime - FootBackingProjection.jump;
        backing.seek(to.isNegative ? Duration.zero : to);
      case ControlCommand.backingForward:
        backing.seek(
          backing.state.player.positionTime + FootBackingProjection.jump,
        );
      case ControlCommand.backingEnd:
        final settings = _backingSettings;
        if (settings == null || !settings.mixOwner.ready) return false;
        unawaited(settings.cycleEnd());
      case _:
        return false;
    }
    return true;
  }

  /// Selects [item] and shows its page.
  void _selectBacking(BackingPlayer backing, BackingItem item) {
    backing.select(item.digest);
    emit(
      state.copyWith(
        footBackingPage: FootBackingProjection.pageOfSelection(backing.state),
      ),
    );
  }

  /// Plays or pauses, and says why when the file could not be loaded: as soon
  /// as it fails, since the player may go on to read the file after it.
  Future<void> _playBacking(BackingPlayer backing) async {
    _toldBackingFailures = backing.state.failureCount;
    final failed = backing.states.listen(_tellBackingFailure);
    await backing.play();
    await failed.cancel();
    _tellBackingFailure(backing.state);
  }

  void _tellBackingFailure(BackingState backing) {
    if (isClosed || _closing || backing.failureCount <= _toldBackingFailures) {
      return;
    }
    _toldBackingFailures = backing.failureCount;
    emit(
      state.copyWith(
        footBackingFailures: state.footBackingFailures + 1,
        footBackingFailure: backing.failure,
      ),
    );
  }

  /// The list can get shorter under the page in view.
  void _onBackingProjection(FootBackingProjection projection) {
    if (projection.page != state.footBackingPage) {
      emit(state.copyWith(footBackingPage: projection.page));
    }
    if (state.mode == InteractionMode.backing) _pushProjected();
  }
}
