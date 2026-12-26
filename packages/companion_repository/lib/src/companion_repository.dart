import 'package:companion_repository/src/companion_console.dart';
import 'package:companion_repository/src/companion_state.dart';

/// Pairs phones and tablets, and runs the session of each connected one.
abstract class CompanionRepository {
  /// How things are now.
  CompanionState get state;

  /// Each new [state].
  Stream<CompanionState> get states;

  /// Reads the paired devices and whether the server is on.
  Future<void> load();

  /// Turns the server on or off.
  Future<void> setEnabled({required bool enabled});

  /// Shows a code, and a new one when it is used up, until [closePairing].
  void openPairing();

  /// Ends the code.
  void closePairing();

  /// Forgets a device and ends its link.
  Future<void> forget(String deviceId);

  /// Gives the console to the devices. The server starts now when it is
  /// enabled.
  void attach(CompanionConsole console);

  /// Refuses new commands, says goodbye to every device and frees the port.
  Future<void> close();
}
