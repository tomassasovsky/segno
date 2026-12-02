/// The Wi-Fi client the composition root builds. The posix_spawn runners it
/// takes come from `package:update_repository/system.dart`.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:wifi_client/wifi_client.dart' show createWifiClient;
