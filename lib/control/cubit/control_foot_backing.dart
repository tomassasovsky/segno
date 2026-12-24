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
      state.mode == InteractionMode.backing;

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
    if (backing == null || _takeLocked()) return false;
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
        unawaited(
          settings.setEnd(switch (settings.mixOwner.live.end) {
            BackingEnd.stop => BackingEnd.repeat,
            BackingEnd.repeat => BackingEnd.next,
            BackingEnd.next => BackingEnd.stop,
          }),
        );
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

  /// Plays or pauses, and says why when the file could not be loaded.
  Future<void> _playBacking(BackingPlayer backing) async {
    final failures = backing.state.failureCount;
    await backing.play();
    if (isClosed || _closing || backing.state.failureCount == failures) return;
    emit(
      state.copyWith(
        footBackingFailures: state.footBackingFailures + 1,
        footBackingFailure: backing.state.failure,
      ),
    );
  }
}
