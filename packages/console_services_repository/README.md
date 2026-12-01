# console_services_repository

The console's services from its operating system, as the app uses them:
presses of the rear power button, the service notifications that tell
systemd the app is up and how it is (`segno.service` is `Type=notify`, and
`segno-mark-good` judges an update by the heartbeat, #976), and the screen
captures `segno-capture` asks for (#1555). Each changes only when the console
image's contract with the app does.

`ConsoleServicesRepository` takes the clients that speak to each:

- `power_key_client`'s `PowerKeySource`, or null without a power button;
- `systemd_notify_client`'s notifier, or null when systemd is not listening;
- `screen_capture_client`'s request stream and writer.

The app constructs them in `lib/app/run_segno.dart` through
`package:console_services_repository/system.dart`, which nothing else
imports. The main screen gets all three; the readout screen gets only the
captures, because it has no power button and sends no notifications. The
power host's `PowerInputsCubit` reads the presses, the app's `BootReadiness`
sends the notifications, and the `ScreenCaptureCubit` under each screen
writes its captures.

## Usage

```dart
import 'dart:io';

import 'package:console_services_repository/console_services_repository.dart';
import 'package:console_services_repository/system.dart';

ConsoleServicesRepository consoleServices({required bool appliance}) =>
    ConsoleServicesRepository(
      powerKey: openPowerKeySource(
        appliance: appliance,
        warn: print,
        error: (message, {error, stack}) => print('$message: $error'),
      ),
      notify: systemdNotifyFromEnvironment(Platform.environment),
      captureRequests: screenCaptureRequests(appliance: appliance),
      saveCapture: saveScreenCapture,
    );
```

## Testing

Pure Dart package:

```sh
dart test
```

The tests pass fakes for the three clients.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
