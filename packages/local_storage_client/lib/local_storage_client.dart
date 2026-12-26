/// Local key-value persistence for Segno.
///
/// `KeyValueStore` is the store a repository depends on.
/// `SharedPreferencesKeyValueStore` implements it, and `JsonFileKeyValueStore`
/// does on Linux; the composition root constructs one. Tests use
/// `FakeKeyValueStore` from `testing.dart`.
library;

export 'src/json_file_key_value_store.dart';
export 'src/key_value_store.dart';
export 'src/shared_preferences_key_value_store.dart';
