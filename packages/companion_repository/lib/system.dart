/// The server the composition root builds.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no client.
library;

export 'package:companion_server_client/companion_server_client.dart'
    show CompanionServerClient, HttpCompanionServerClient;
