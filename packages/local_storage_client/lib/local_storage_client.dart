/// Local key-value persistence for Segno.
///
/// `KeyValueStore` is the store a repository depends on. `FakeKeyValueStore`
/// is the in-memory implementation. The shared_preferences implementation
/// lives in the app and is constructed from `lib/app/run_segno.dart`.
library;

export 'src/fake_key_value_store.dart';
export 'src/key_value_store.dart';
