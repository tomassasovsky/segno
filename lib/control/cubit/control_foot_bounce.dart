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

  /// Every Bounce role fires on contact but Undo while its Hold is Redo.
  void _onBouncePress(PedalButton button) {
    if (_bounceEditable) _syncBounce();
    if (button != PedalButton.undo || state.footBounce.redo == null) {
      _dispatchBounce(button);
      return;
    }
    if (!_bounceEditable || !_projectBounce().enabled(button)) return;
    _armGesture(
      _undoGesture,
      cue: button,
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
    double? longest;
    if (choosing) {
      final measured = selection.render.sources.isEmpty
          ? null
          : _looper.measureBounce(selection.render);
      verdict = measured?.result;
      plan = measured?.plan;
      if (plan == null && selection.render.lengthBars == null) {
        // One alone always has a cycle: its own, at the tempo it plays at.
        for (final source in selection.render.sources) {
          final alone = _looper
              .measureBounce(SelectedRender(sources: {source}))
              .plan
              ?.bars;
          if (alone != null) longest = math.max(longest ?? 0, alone);
        }
      }
    }
    final route = selection.route;
    final inPlace = route == null ? null : _looper.bounceInPlace(route);
    return selection.reading(
      verdict: verdict,
      plan: plan,
      longestBars: longest,
      undone: inPlace == null ? selection.undone : !inPlace,
      undo: _looper.latestBounce(redo: false),
      redo: _looper.latestBounce(redo: true),
    );
  }

  /// Follows the rig: another Session forgets the flow, and an edit on a
  /// source changes what the engine says about it.
  void _syncBounce() {
    if (_bounceSession != _looper.sessionRevision) {
      _bounceSession = _looper.sessionRevision;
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
    final (:result, :run) = _looper.bounce(
      bounce.render,
      destination: bounce.destination!,
      keepSources: bounce.keepSources,
    );
    if (run == null) {
      _noticeBounce(FootBounceNotice.of(result));
      return;
    }
    _bounceRun = run;
    _showBounce(bounce.copyWith(step: FootBounceStep.bouncing, percent: 0));
    unawaited(_followBounce(run, bounce.destination!));
  }

  Future<void> _followBounce(BounceRun run, int destination) async {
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
    if (shown) {
      _showBounce(
        outcome.landed
            ? state.footBounce.copyWith(
                step: FootBounceStep.done,
                route: _looper.latestBounce(redo: false)!.bounce,
                undone: false,
              )
            : state.footBounce.copyWith(step: FootBounceStep.destination),
      );
      if (!outcome.landed) _noticeBounce(FootBounceNotice.of(outcome.result));
    } else if (outcome.landed) {
      _noticeBounce(FootBounceNotice.landed, track: destination);
    }
  }

  /// Undoes or repeats a Bounce made here. The repository says why one
  /// changed nothing.
  Future<void> _recoverBounce({required bool redo}) async {
    final target = _looper.latestBounce(redo: redo);
    if (target == null || _bounceRecovering) return;
    final channel = target.bounce.destination;
    final visit = _surfaceVisit;
    final session = _looper.sessionRevision;
    final before = state.footBounce;
    _bounceRecovering = true;
    final EngineResult result;
    try {
      result = redo
          ? await _looper.redoBounce(channel: channel)
          : await _looper.undoBounce(channel: channel);
    } finally {
      _bounceRecovering = false;
    }
    if (isClosed || _looper.sessionRevision != session || !result.isOk) return;
    if (!identical(visit, _surfaceVisit)) return;
    // The player went on choosing meanwhile: that stays.
    _showBounce(
      state.footBounce.chosenAs(before)
          ? const FootBounceSelection().copyWith(
              step: FootBounceStep.done,
              route: target.bounce,
              undone: !redo,
            )
          : state.footBounce,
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
