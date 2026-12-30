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
  of it. `JsonFileKeyValueStore` keeps the same file and format and replaces it
  in one step.
- With `JsonFileKeyValueStore` a change holds at once and completes without
  waiting for the drive, and a drive that takes nothing never makes it throw.
  It is written within 0.1 s, after the write under way if there is one. After
  a failed write the store tries again with the next change and every 5 s, so
  the last values are saved once there is room.
- `setAll` makes several changes as one: the file has all of them or none.
- `save` is for a caller that waits to tell the player, with nothing in force
  yet. It waits for the drive and, when it refuses, puts the old values back
  and throws a `KeyValueStoreException`. Of saves that overlap on a key, a
  refused one leaves the last value that was not refused.
- `flush` waits for every change so far and leaves them in place when it
  throws. Neither waits more than 4 s: a drive that hangs counts as one that
  refuses. A write that ends after that is followed by one with what the store
  has then.
- Anything already in force uses the ordinary setters.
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
