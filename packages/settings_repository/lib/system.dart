/// The key-value store the composition root builds.
///
/// Only `lib/app/run_segno.dart` and the flavor mains import this library.
/// Cubits and views import the package's main library, which holds no
/// client factory.
library;

export 'package:local_storage_client/local_storage_client.dart'
    show JsonFileKeyValueStore, SharedPreferencesKeyValueStore;
