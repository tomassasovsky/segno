import 'package:companion_protocol/companion_protocol.dart';
import 'package:looper_repository/looper_repository.dart';

/// Changes that run one after another, so that each goes by what the one
/// before it left.
class SessionTurns {
  /// Creates [SessionTurns] for the sessions of [_looper].
  new(this._looper);

  final LooperRepository _looper;
  final _last = <Object, Future<void>>{};

  /// Runs [change] after those of the same [thing] before it. It is refused
  /// when another session was opened until then.
  Future<CommandAnswer> run(
    Object thing,
    Future<CommandAnswer> Function() change,
  ) {
    final revision = _looper.sessionRevision;
    final done = (_last[thing] ?? Future<void>.value()).then(
      (_) async => revision == _looper.sessionRevision
          ? await change()
          : const CommandAnswer.refused(CommandReason.sessionBusy),
    );
    _last[thing] = done.then((_) {}, onError: (_) {});
    return done;
  }
}
