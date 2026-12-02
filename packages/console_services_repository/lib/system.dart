/// What the composition root constructs for the console's services: the
/// power key source, the systemd notifier, and the screen capture trigger
/// and writer.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:power_key_client/power_key_client.dart'
    show PowerKeySource, openPowerKeySource;
export 'package:screen_capture_client/screen_capture_client.dart'
    show saveScreenCapture, screenCaptureRequests;
export 'package:systemd_notify_client/systemd_notify_client.dart'
    show SystemdNotify, systemdNotifyFromEnvironment;
