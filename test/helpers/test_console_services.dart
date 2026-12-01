import 'package:console_services_repository/console_services_repository.dart';
import 'package:power_key_client/power_key_client.dart';

/// The console's services for a test: [powerKey] when the test presses the
/// power button, [notify] when it reads what systemd was told, and
/// [captureRequests] and [saveCapture] when it asks for screen captures.
/// Nothing is asked and nothing is written otherwise.
ConsoleServicesRepository testConsoleServices({
  PowerKeySource? powerKey,
  bool Function(String state)? notify,
  Stream<void> captureRequests = const Stream<void>.empty(),
  SaveScreenCapture? saveCapture,
}) => ConsoleServicesRepository(
  captureRequests: captureRequests,
  saveCapture:
      saveCapture ??
      ({required screen, required at, required png, required kept}) async => '',
  powerKey: powerKey,
  notify: notify,
);
