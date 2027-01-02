import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';

/// Switches of the console, for fingers that are quicker than its answers: a
/// second tap turns what the first one asked for around, not what the console
/// said before.
class Switches {
  new({required this._console});

  final ConsoleRepository _console;

  /// What the last tap asked of each switch, by what it sets, until the
  /// console answers.
  final Map<Object, ({int tap, bool on})> _asked = {};
  int _lastTap = 0;

  /// Turns the switch that [command] sets around, or sets it [to] that. It is
  /// [now] what the console said, or null before it did.
  Future<void> turn(
    Command Function(bool on) command, {
    required bool? now,
    bool? to,
  }) async {
    final control = command(true).control;
    final before = _asked[control]?.on ?? now;
    if (before == null || before == to) return;
    final asked = (tap: ++_lastTap, on: to ?? !before);
    _asked[control] = asked;
    await _console.edit(command(asked.on), back: command(before));
    if (_asked[control] == asked) _asked.remove(control);
  }
}
