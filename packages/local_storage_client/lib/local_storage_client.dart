/// Local key-value persistence for Segno, backed by shared_preferences.
///
/// `KeyValueStore` is the store a repository depends on.
/// `SharedPreferencesKeyValueStore` implements it; the composition root
/// constructs it. Tests use `FakeKeyValueStore` from `testing.dart`.
library;

export 'src/key_value_store.dart';
export 'src/shared_preferences_key_value_store.dart';
