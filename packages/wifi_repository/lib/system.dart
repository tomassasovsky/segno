/// The Wi-Fi client the composition root builds, and its runner types.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:wifi_client/wifi_client.dart'
    show RunHelper, RunningHelper, StartHelper, createWifiClient;
