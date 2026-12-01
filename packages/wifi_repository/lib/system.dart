/// The Wi-Fi client the composition root builds, its runner types, and the
/// posix_spawn runners it passes to it.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:spawn_process/spawn_process.dart'
    show runProcess, startProcess;
export 'package:wifi_client/wifi_client.dart'
    show RunningHelper, createWifiClient;
