# local_storage_client

Data client for local key-value storage in Segno. `KeyValueStore` is a small
asynchronous interface for reading and writing integers, strings, booleans
and doubles by key. `FakeKeyValueStore` is the in-memory implementation.
`settings_repository` depends on the interface. The app constructs
`SharedPreferencesKeyValueStore` (`lib/app/shared_preferences_key_value_store.dart`)
and passes it to `SettingsRepository` in `lib/app/run_segno.dart`.

## Usage

```dart
import 'package:local_storage_client/local_storage_client.dart';

Future<void> rememberBufferSize(KeyValueStore store) async {
  await store.setInt('buffer_frames', 128);
  final frames = await store.getInt('buffer_frames'); // 128
  await store.setBool('metronome_on', value: true);
  await store.remove('buffer_frames');
}
```

## Notes

- Reads return `null` for a key that has no value. `clear` removes every key.
- Repositories depend on `KeyValueStore`, not on `shared_preferences`.
- `FakeKeyValueStore` keeps values in a map. Reading a value as a different
  type throws.

## Testing

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
