import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/src/console_mirror.dart';
import 'package:console_repository/src/control_hold.dart';
import 'package:console_repository/src/control_values.dart';
import 'package:console_repository/src/link_clock.dart';

/// Sends what the player does, and takes it back.
class ConsoleCommands {
  /// Creates [ConsoleCommands] that go out through [_say] while the console
  /// [_listens].
  new({
    required this._mirror,
    required this._clock,
    required this._listens,
    required this._say,
  });

  static const int _maxSteps = 40;

  final ConsoleMirror _mirror;
  final LinkClock _clock;
  final bool Function() _listens;
  final void Function(ClientMessage message) _say;

  final Map<int, void Function(CommandAnswer answer)> _waiting = {};
  final Set<_Hold> _holds = {};
  final List<_Step> _steps = [];
  final StreamController<void> _stepChanges = StreamController.broadcast(
    sync: true,
  );
  final StreamController<CommandReason> _refusals =
      StreamController.broadcast();

  int _lastId = 0;
  bool _linked = false;

  /// Counts what ends every gesture: a new link, start or session.
  int _round = 0;
  Future<void> _undone = Future.value();

  /// See `ConsoleRepository.refusals`.
  Stream<CommandReason> get refusals => _refusals.stream;

  /// See `ConsoleRepository.undoDepth`.
  Stream<int> get undoDepth =>
      nowAndLater(() => _steps.length, _stepChanges.stream);

  /// A new link is there.
  void linked() {
    _lastId = 0;
    _linked = true;
  }

  /// The link is gone, and with it every answer.
  void unlinked() {
    _linked = false;
    startOver();
    final waiting = [..._waiting.values];
    _waiting.clear();
    for (final done in waiting) {
      done(const CommandAnswer.failed());
    }
  }

  /// The console has other loops now. A finger that is still down must not
  /// move them, and a step back would put an old song's value in the new one.
  void startOver() {
    _round++;
    for (final hold in [..._holds]) {
      hold._end();
    }
    _forgetSteps();
  }

  /// The console answered a command.
  void answered(Result result) =>
      _waiting.remove(result.id)?.call(result.answer);

  /// Sends [command]. When it is done, [back] takes it back.
  Future<CommandAnswer> send(Command command, {Command? back}) {
    final answered = Completer<CommandAnswer>();
    final round = _round;
    _give(command, at: _clock.consoleNow, (answer) {
      if (round == _round && answer.status == ResultStatus.ok) {
        if (answer.undo case final undo?) {
          _remember(_Step(UndoEdit(undo)));
        } else if (back != null) {
          _remember(_Step(back, left: _mirror.settingFor(command)));
        }
      }
      if (_reasonAgainst(command, answer) case final reason?) _refuse(reason);
      answered.complete(answer);
    });
    return answered.future;
  }

  /// A finger touches the control that [back] sets.
  ControlHold hold({required Command back, bool isTaps = false}) {
    final hold = _Hold(this, back, isTaps: isTaps, isOver: !_linked);
    _holds.add(hold);
    return hold;
  }

  /// Takes the last step back. What was just tapped is the last one, also while
  /// more taps could follow.
  Future<void> undo() {
    final at = _clock.consoleNow;
    final tapped = Future.wait([
      for (final hold in [..._holds])
        if (hold._isTaps) hold.release(),
    ]);
    // Two quick ones: the second has to see what the first one did.
    return _undone = _undone.then((_) => tapped).then((_) => _undoOne(at));
  }

  Future<void> _undoOne(int at) async {
    if (_steps.isEmpty) return;
    if (!_listens()) return _refuse(CommandReason.failed);
    while (_steps.isNotEmpty) {
      final step = _steps.removeLast();
      _stepsChanged();
      final now = _mirror.settingFor(step.back);
      // Someone else moved it since: it is theirs now.
      if (step.left != null && now != null && !sameSetting(now, step.left)) {
        continue;
      }
      final answered = Completer<void>();
      _give(step.back, at: at, (answer) {
        if (_reasonAgainst(step.back, answer) case final reason?) {
          _refuse(reason);
        }
        answered.complete();
      });
      return await answered.future;
    }
  }

  void _give(
    Command command,
    void Function(CommandAnswer answer) done, {
    required int at,
  }) {
    if (!_listens()) return done(const CommandAnswer.failed());
    final id = ++_lastId;
    _waiting[id] = done;
    _say(Do(id: id, revision: _mirror.revision, at: at, command: command));
  }

  /// What to tell the player about [answer], or null when there is nothing.
  CommandReason? _reasonAgainst(Command command, CommandAnswer answer) {
    if (answer.status == ResultStatus.ok) return null;
    final reason = answer.reason ?? CommandReason.failed;
    // It was on its way for longer than the clock says it can be.
    if (reason == CommandReason.tooLate) _clock.measure();
    final isQuestion =
        command is OpenSession && reason == CommandReason.wouldInterrupt;
    return isQuestion || reason == CommandReason.replaced ? null : reason;
  }

  void _refuse(CommandReason reason) {
    if (!_refusals.isClosed) _refusals.add(reason);
  }

  void _remember(_Step step) {
    _steps.add(step);
    if (_steps.length > _maxSteps) _steps.removeAt(0);
    _stepsChanged();
  }

  void _forgetSteps() {
    if (_steps.isEmpty) return;
    _steps.clear();
    _stepsChanged();
  }

  void _stepsChanged() => _stepChanges.add(null);

  /// Ends it for good.
  void close() {
    unlinked();
    unawaited(_stepChanges.close());
    unawaited(_refusals.close());
  }
}

/// One step to undo: [back] puts the old value back, as long as the console
/// still has the value that was [left] there.
class _Step {
  const new(this.back, {this.left});

  final Command back;

  /// Null when the console did not say it.
  final Object? left;
}

class _Hold implements ControlHold {
  new(
    this._commands,
    this._back, {
    required this._isTaps,
    required this._isOver,
  });

  /// 25 a second.
  static const Duration _pause = Duration(milliseconds: 40);

  final ConsoleCommands _commands;
  final Command _back;
  final bool _isTaps;
  final Completer<CommandAnswer?> _released = Completer();

  /// Whether the console takes nothing more of it, nor a step to undo.
  bool _isOver;
  bool _lifted = false;

  @override
  bool get ended => _isOver || _lifted;

  bool _refused = false;
  Timer? _resting;
  ({Command command, int at})? _next;
  Command? _turned;
  int _unanswered = 0;
  CommandAnswer? _answer;

  /// The step to undo, once the console took a value.
  _Step? _step;

  @override
  void turn(Command command) {
    if (_lifted) return;
    if (!_commands._listens()) return _refuse(CommandReason.failed);
    if (_isOver || command == _turned) return;
    _turned = command;
    _commands._mirror.hold(this, command);
    _next = (command: command, at: _commands._clock.consoleNow);
    if (_resting == null) _sendNext();
  }

  void _sendNext() {
    final next = _next;
    _next = null;
    _resting = next == null ? null : Timer(_pause, _sendNext);
    if (next == null) return;
    _unanswered++;
    _commands._give(next.command, at: next.at, (answer) {
      _unanswered--;
      _answer = answer;
      if (answer.status == ResultStatus.ok) {
        _step = _Step(_back, left: _commands._mirror.settingFor(next.command));
      }
      final reason = _commands._reasonAgainst(next.command, answer);
      if (reason != null) _refuse(reason);
      _settle();
    });
  }

  void _refuse(CommandReason reason) {
    if (_refused) return;
    _refused = true;
    _commands._refuse(reason);
  }

  @override
  Future<CommandAnswer?> release() {
    _lifted = true;
    _settle();
    return _released.future;
  }

  void _end() {
    _isOver = true;
    _next = null;
    _resting?.cancel();
    _resting = null;
    _commands._mirror.letGo(this);
    _settle();
  }

  /// Lets the control go once the finger is up and nothing is on its way.
  void _settle() {
    if (!_lifted || _next != null || _unanswered > 0) return;
    if (_released.isCompleted) return;
    _resting?.cancel();
    _commands._mirror.letGo(this);
    _commands._holds.remove(this);
    if (_step case final step? when !_isOver) _commands._remember(step);
    _released.complete(_answer);
  }
}
