# midi_client

Data client for native MIDI input on Segno. `MidiClient` wraps the
`le_midi_*` input functions (list ports, open, close) and delivers each
message to a Dart callback; it owns the native callable that carries them. It
takes a `MidiBindings`. The app passes `NativeMidiBindings` from
`package:midi_client/native.dart`, which calls the bundled `segno_engine`
library through the same `@Native` code asset the engine publishes. Tests pass
`FakeMidiBindings`.

`midi_client` does not implement `ControllerSource`.
`midi_device_repository` adapts a `MidiClient` to that interface and decides
which device is open.

## Usage

```dart
import 'package:midi_client/midi_client.dart';
import 'package:midi_client/native.dart';

void openFirstInput() {
  final client = openNativeMidiClient();
  final devices = client.enumerate();
  if (devices.isEmpty) return;
  client.open(devices.first.id, (status, data1, data2, timestampMicros) {
    print('$status $data1 $data2 at $timestampMicros us');
  });
}
```

## Notes

- The MIDI functions live in the `segno_engine` native library. This package
  declares the MIDI calls it makes and resolves the code asset
  `package:segno_engine/segno_engine`. It does not depend on the
  `segno_engine` Dart package: the asset comes from the `segno_engine`
  package the app depends on. `segno_engine`'s tests check that
  `le_midi_info` and the callback type here match its generated bindings.
- Creating a `MidiClient` throws `MidiException` when the platform has no
  MIDI backend. `open` and `close` return the native result code, where 0
  means success.
- After `close` or `dispose` returns, the callback passed to `open` is not
  called again, not even for messages already queued for the isolate.
- Device ids are stable per platform (the CoreMIDI unique id on macOS, the
  port name on ALSA and WinMM).

## Testing

```sh
dart test
```

The tests inject fake bindings, so they do not need the native library.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
