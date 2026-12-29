import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/app/mix_settings_coordinator.dart';

/// Holds the companion app's mix edits while the mix owner takes none.
///
/// The owner refuses every edit while a controller writes, on any track, and
/// puts a notice on the console for it. A phone at the other end of the stage
/// cannot know that a foot is on a pedal, so its edit waits here, the newest
/// one of each control, and goes in when that work ends.
class WaitingEdits {
  /// Creates a [WaitingEdits] in front of [_mix].
  new({
    required this._mix,
    required this._looper,
    required this._fxPersistence,
    required this._shutsDown,
  }) {
    _transitions = _fxPersistence.sessionTransitions.listen((active) {
      // What waits was meant for the session that goes.
      if (active) _refuseAll(CommandReason.sessionBusy);
    });
  }

  final MixSettingsCoordinator _mix;
  final LooperRepository _looper;
  final FxChainPersistence _fxPersistence;
  final bool Function() _shutsDown;
  late final StreamSubscription<bool> _transitions;
  final _waiting = <Object, _WaitingEdit>{};
  bool _flushing = false;
  bool _closed = false;

  /// Runs [write], now or as soon as the mix owner takes edits. [refusal]
  /// says why it cannot be done, or null; it is asked on arrival and again
  /// before a [write] that waited. An edit that still waits for the same
  /// [control] is `replaced`.
  Future<CommandAnswer> run(
    Object control, {
    required CommandReason? Function() refusal,
    required Future<CommandAnswer> Function() write,
  }) async {
    final refused = _refusal(_looper.sessionRevision) ?? refusal();
    if (refused != null) return CommandAnswer.refused(refused);
    _waiting
        .remove(control)
        ?.answer
        .complete(const CommandAnswer.refused(CommandReason.replaced));
    if (_mix.acceptingEdits) return await write();
    final edit = _WaitingEdit(
      revision: _looper.sessionRevision,
      refusal: refusal,
      write: write,
    );
    _waiting[control] = edit;
    unawaited(_flush());
    return await edit.answer.future;
  }

  CommandReason? _refusal(int revision) {
    if (_closed || _shutsDown()) return CommandReason.notReady;
    if (_fxPersistence.sessionTransitionActive) {
      return CommandReason.sessionBusy;
    }
    if (revision != _looper.sessionRevision) return CommandReason.staleRevision;
    return _mix.recoveryRequired ? CommandReason.notSaved : null;
  }

  Future<void> _flush() async {
    if (_flushing) return;
    _flushing = true;
    while (_waiting.isNotEmpty) {
      await _mix.exclusiveSettled;
      if (!_mix.acceptingEdits && !_mix.recoveryRequired) {
        // New work came in between, or the owner has closed. The timer keeps
        // the second case from spinning until [close].
        await Future<void>.delayed(const Duration(milliseconds: 1));
        continue;
      }
      // All in one turn, so the owner writes them together.
      final edits = [..._waiting.values];
      _waiting.clear();
      for (final edit in edits) {
        // One that breaks must not take the others with it.
        try {
          final refused = _refusal(edit.revision) ?? edit.refusal();
          edit.answer.complete(
            refused == null ? edit.write() : CommandAnswer.refused(refused),
          );
        } on Object catch (error, stack) {
          edit.answer.completeError(error, stack);
        }
      }
    }
    _flushing = false;
  }

  void _refuseAll(CommandReason reason) {
    final edits = [..._waiting.values];
    _waiting.clear();
    for (final edit in edits) {
      edit.answer.complete(CommandAnswer.refused(reason));
    }
  }

  /// Refuses what still waits and every later edit.
  Future<void> close() async {
    _closed = true;
    _refuseAll(CommandReason.notReady);
    await _transitions.cancel();
  }
}

class _WaitingEdit {
  new({required this.revision, required this.refusal, required this.write});

  /// The session it was meant for.
  final int revision;
  final CommandReason? Function() refusal;
  final Future<CommandAnswer> Function() write;
  final answer = Completer<CommandAnswer>();
}
