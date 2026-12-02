import 'package:power_key_client/power_key_client.dart';
import 'package:systemd_notify_client/systemd_notify_client.dart';

/// Writes [png] as [screen]'s capture taken at [at], keeps that screen's
/// newest [kept] captures, and returns where it landed.
typedef SaveScreenCapture = Future<String> Function({
  required String screen,
  required DateTime at,
  required List<int> png,
  required int kept,
});

/// The console's services from its operating system, as the app uses them:
/// presses of the rear power button, the service notifications that tell
/// systemd the app is up and how it is, and the screen captures
/// `segno-capture` asks for.
///
/// Each one changes only when the console image's contract with the app
/// does. The composition root passes the clients that speak to each, and
/// leaves out what a screen does not have: the readout has no power button
/// and sends no notifications, and the macOS dev host has neither.
///
/// It lives as long as the app that the composition root gives it to: the
/// power button's reader is opened once at boot, and [close], which the
/// app's teardown calls, releases its grab and stops its reader.
class ConsoleServicesRepository {
  /// Creates a [ConsoleServicesRepository] over the clients the composition
  /// root opened. [_powerKey] is null without a power button, and [_notify]
  /// is null when systemd is not listening.
  new({
    required this.captureRequests,
    required this._saveCapture,
    this._powerKey,
    this._notify,
  });

  final SaveScreenCapture _saveCapture;
  final PowerKeySource? _powerKey;
  final SystemdNotify? _notify;

  /// Each short press of the rear power button; never anything without one.
  Stream<void> get powerKeyPresses =>
      _powerKey?.presses ?? const Stream<void>.empty();

  /// Whether systemd listens for this process's notifications.
  bool get underSystemd => _notify != null;

  /// Sends systemd [state], one or more newline-separated `KEY=VALUE`
  /// assignments (`READY=1`, `STATUS=...`), and says whether it was sent.
  /// False when systemd is not listening.
  bool notifySystemd(String state) => _notify?.call(state) ?? false;

  /// Each request for a capture of the screens.
  final Stream<void> captureRequests;

  /// How many captures of each screen are kept. Older ones are deleted as a
  /// new one lands, so repeated captures cannot fill `/data`.
  static const capturesKept = 5;

  /// Writes [png] as [screen]'s capture taken at [at], keeping that screen's
  /// newest [capturesKept], and returns where it landed. Callers write one
  /// capture of a screen at a time.
  Future<String> saveScreenCapture({
    required String screen,
    required DateTime at,
    required List<int> png,
  }) => _saveCapture(screen: screen, at: at, png: png, kept: capturesKept);

  /// Closes the power button's reader, which releases its grab on the device
  /// and stops its isolate. Nothing to do without a power button.
  Future<void> close() async => await _powerKey?.close();
}
