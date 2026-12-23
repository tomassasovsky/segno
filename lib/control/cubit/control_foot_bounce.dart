part of 'control_cubit.dart';

extension _FootBounceControl on ControlCubit {
  bool get _bounceEditable =>
      !isClosed &&
      !_inputRetired &&
      !_takeLocked() &&
      state.mode == InteractionMode.bounce &&
      !_fxPersistence.sessionTransitionActive;

  FootBounceProjection _projectBounce() =>
      projectFootBounce(state.footBounce, _l, bank: state.activeBank);

  /// Every Bounce role fires on contact but Undo, whose Hold is Redo.
  void _onBouncePress(PedalButton button) {
    if (button != PedalButton.undo) {
      _dispatchBounce(button);
      return;
    }
    if (!_bounceEditable) return;
    _syncBounce();
    if (!_projectBounce().enabled(button)) return;
    _armGesture(
      _undoGesture,
      cue: state.footBounce.redo == null ? null : button,
      onTap: () => _dispatchBounce(button),
      onHold: () => _dispatchBounce(button, hold: true),
    );
  }

  bool _dispatchBounce(PedalButton button, {bool hold = false}) {
    if (button == PedalButton.mode) {
      setMode(InteractionMode.record);
      return true;
    }
    if (!_bounceEditable) return false;
    // Not every edit on a source moves the LooperState.
    _syncBounce();
    final projection = _projectBounce();
    if (!projection.enabled(button)) return false;
    final bounce = state.footBounce;
    final sources = bounce.step == FootBounceStep.sources;
    switch (button) {
      case PedalButton.recPlay:
        if (sources) {
          _showBounce(bounce.copyWith(step: FootBounceStep.destination));
        } else {
          _commitBounce(bounce);
        }
      case PedalButton.stop:
        _showBounce(
          bounce.copyWith(step: FootBounceStep.sources, clearDestination: true),
        );
      case PedalButton.undo:
        unawaited(_recoverBounce(redo: hold));
      case PedalButton.clear:
        _showBounce(switch (bounce.step) {
          FootBounceStep.sources => bounce.copyWith(
            render: bounce.render.copyWith(
              tails: bounce.render.tails == RenderTailRule.wrap
                  ? RenderTailRule.cut
                  : RenderTailRule.wrap,
            ),
          ),
          FootBounceStep.done => const FootBounceSelection(),
          _ => bounce.copyWith(keepSources: !bounce.keepSources),
        });
      case PedalButton.bank:
        toggleBank();
      case PedalButton.track1:
      case PedalButton.track2:
      case PedalButton.track3:
      case PedalButton.track4:
        final channel = projection.channelOf(button)!;
        if (!sources) {
          _showBounce(bounce.copyWith(destination: channel));
          break;
        }
        final chosen = {...bounce.render.sources};
        if (!chosen.remove(channel)) chosen.add(channel);
        _showBounce(
          bounce.copyWith(render: bounce.render.copyWith(sources: chosen)),
        );
      case PedalButton.mode:
        break;
    }
    return true;
  }

  /// Shows [selection] with the engine's verdict on it.
  void _showBounce(FootBounceSelection selection) =>
      emit(state.copyWith(footBounce: _readBounce(selection)));

  FootBounceSelection _readBounce(FootBounceSelection selection) {
    final choosing =
        selection.step == FootBounceStep.sources ||
        selection.step == FootBounceStep.destination;
    // One being made keeps the plan it was started with.
    var verdict = selection.verdict;
    var plan = selection.plan;
    if (choosing) {
      final measured = selection.render.sources.isEmpty
          ? null
          : _looper.measureRender(selection.render);
      verdict = measured?.result;
      plan = measured?.plan;
    }
    final undo = _bounceAt(redo: false);
    final redo = _bounceAt(redo: true);
    return selection.reading(
      verdict: verdict,
      plan: plan,
      undo: undo?.step,
      redo: redo?.step,
    );
  }

  /// The newest Bounce made here that can still be undone, or the oldest
  /// undone one that can be redone.
  ({int index, BounceStep step})? _bounceAt({required bool redo}) {
    for (
      var i = redo ? _bouncesIn : _bouncesIn - 1;
      i >= 0 && i < _bounces.length;
      i += redo ? 1 : -1
    ) {
      final step = _looper.bounceStep(
        channel: _bounces[i].destination,
        redo: redo,
      );
      if (step != null) return (index: i, step: step);
    }
    return null;
  }

  /// Follows the rig: another Session forgets the flow, and an edit on a
  /// source changes what the engine says about it.
  void _syncBounce() {
    if (_bounceSession != _looper.sessionRevision) {
      _bounceSession = _looper.sessionRevision;
      _bounces.clear();
      _bouncesIn = 0;
      _dropBounceRun();
      if (state.footBounce != const FootBounceSelection()) {
        _showBounce(const FootBounceSelection());
      }
      return;
    }
    if (state.mode != InteractionMode.bounce) return;
    final next = _readBounce(state.footBounce);
    if (next != state.footBounce) emit(state.copyWith(footBounce: next));
  }

  void _enterBounce() {
    _bounceSession = _looper.sessionRevision;
    emit(
      state
          .entering(InteractionMode.bounce)
          .copyWith(footBounce: _readBounce(const FootBounceSelection())),
    );
  }

  /// Ends the run in hand and changes nothing, unless it went in just now.
  void _dropBounceRun() {
    final run = _bounceRun;
    _bounceRun = null;
    run?.cancel();
  }

  void _commitBounce(FootBounceSelection bounce) {
    final route = FootBounceRoute(
      render: bounce.render,
      destination: bounce.destination!,
      keepSources: bounce.keepSources,
      plan: bounce.plan,
    );
    final (:result, :run) = _looper.bounce(
      route.render,
      destination: route.destination,
      keepSources: route.keepSources,
    );
    if (run == null) {
      _noticeBounce(FootBounceNotice.of(result));
      return;
    }
    _bounceRun = run;
    _showBounce(bounce.copyWith(step: FootBounceStep.bouncing, percent: 0));
    unawaited(_followBounce(run, route));
  }

  Future<void> _followBounce(BounceRun run, FootBounceRoute route) async {
    final session = _looper.sessionRevision;
    bool current() => !isClosed && identical(_bounceRun, run);
    final progress = run.progress.listen((progress) {
      if (!current()) return;
      final percent = progress.permille ~/ 10;
      if (percent == state.footBounce.percent) return;
      emit(
        state.copyWith(footBounce: state.footBounce.copyWith(percent: percent)),
      );
    });
    final outcome = await run.outcome;
    unawaited(progress.cancel());
    if (isClosed || _looper.sessionRevision != session) return;
    final shown = current();
    if (shown) _bounceRun = null;
    if (outcome.landed) {
      _bounces
        ..removeRange(_bouncesIn, _bounces.length)
        ..add(route);
      _bouncesIn = _bounces.length;
    }
    if (shown) {
      _showBounce(
        outcome.landed
            ? state.footBounce.copyWith(
                step: FootBounceStep.done,
                route: route,
                undone: false,
              )
            : state.footBounce.copyWith(step: FootBounceStep.destination),
      );
      if (!outcome.landed) _noticeBounce(FootBounceNotice.of(outcome.result));
    } else if (outcome.landed) {
      _noticeBounce(FootBounceNotice.landed, track: route.destination);
    }
  }

  /// Undoes or repeats a Bounce made here. The repository says why one
  /// changed nothing.
  Future<void> _recoverBounce({required bool redo}) async {
    final target = _bounceAt(redo: redo);
    if (target == null || _bounceRecovering) return;
    final route = _bounces[target.index];
    final session = _looper.sessionRevision;
    _bounceRecovering = true;
    final EngineResult result;
    try {
      result = redo
          ? await _looper.redoBounce(channel: route.destination)
          : await _looper.undoBounce(channel: route.destination);
    } finally {
      _bounceRecovering = false;
    }
    if (isClosed || _looper.sessionRevision != session || !result.isOk) return;
    _bouncesIn = redo ? target.index + 1 : target.index;
    if (state.mode != InteractionMode.bounce ||
        state.footBounce.step == FootBounceStep.bouncing) {
      return;
    }
    _showBounce(
      const FootBounceSelection().copyWith(
        step: FootBounceStep.done,
        route: route,
        undone: !redo,
      ),
    );
  }

  void _noticeBounce(FootBounceNotice notice, {int track = 0}) => emit(
    state.copyWith(
      footBounceNotices: state.footBounceNotices + 1,
      footBounceNotice: notice,
      footBounceNoticeTrack: track,
    ),
  );
}
