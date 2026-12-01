/// What the composition root constructs for the console itself: the console
/// facts client, the kernel boot id reader, the systemd notifier, and the
/// screen capture trigger and writer.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:console_facts_client/console_facts_client.dart'
    show DiskSpace, createConsoleFactsClient, readKernelBootId;
export 'package:screen_capture_client/screen_capture_client.dart'
    show saveScreenCapture, screenCaptureRequests;
export 'package:systemd_notify_client/systemd_notify_client.dart'
    show systemdNotifyFromEnvironment;
