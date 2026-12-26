# local_storage_client

Data client for local key-value storage in Segno. `KeyValueStore` is a small
asynchronous interface for reading and writing integers, strings, booleans and
doubles by key. `SharedPreferencesKeyValueStore` implements it with
`shared_preferences`, and `JsonFileKeyValueStore` implements it on Linux, in
the file `shared_preferences` keeps there. `settings_repository` depends on the
interface; the composition root (`lib/app/run_segno.dart`) constructs the store
through `package:settings_repository/system.dart` and passes it to
`SettingsRepository`. Tests use `FakeKeyValueStore` from
`package:local_storage_client/testing.dart`.

## Usage

```dart
import 'package:local_storage_client/local_storage_client.dart';

final KeyValueStore store = SharedPreferencesKeyValueStore();

Future<void> rememberBufferSize(KeyValueStore store) async {
  await store.setInt('buffer_frames', 128);
  final frames = await store.getInt('buffer_frames'); // 128
  await store.setBool('metronome_on', value: true);
  await store.remove('buffer_frames');
}
```

## Notes

- Reads return `null` for a key that has no value. `clear` removes every key.
- `SharedPreferencesKeyValueStore` uses `SharedPreferencesAsync`, the
  uncached API: every read goes to the platform store. Pass a
  `SharedPreferencesAsync` instance to the constructor to substitute one in
  tests.
- On Linux `shared_preferences` rewrites its file in place and drops a write
  error, so a full drive or a power cut can empty the file and nobody hears
  of it. `JsonFileKeyValueStore` keeps the same file and format, replaces it in
  one step and throws a `KeyValueStoreException` when a change is not saved.
- `JsonFileKeyValueStore` moves a file whose content cannot be read to
  `shared_preferences.unreadable-1.json` (then `-2`, and so on), logs it and
  starts empty.
- Repositories depend on `KeyValueStore`, not on `shared_preferences`.
- `FakeKeyValueStore` keeps values in a map. Reading a value as a different
  type throws.

## Testing

```sh
flutter test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
