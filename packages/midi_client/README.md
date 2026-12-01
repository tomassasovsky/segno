# midi_client

Data client for native MIDI on Segno. `MidiClient` wraps the `le_midi_*`
input functions (list ports, open, close) and `MidiOutClient` wraps the
`le_midi_out_*` output functions. Both take a `MidiBindings`. The app passes
`NativeMidiBindings` from `package:midi_client/native.dart`, which calls the
bundled `segno_engine` library through the same `@Native` code asset the
engine publishes. Tests pass `FakeMidiBindings`.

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
  print(devices.first.name);
}
```

## Notes

- The MIDI functions live in the `segno_engine` native library. This package
  declares the MIDI calls it makes and resolves
  `package:segno_engine/segno_engine`. It does not depend on the
  `segno_engine` Dart package.
- Creating a `MidiClient` or `MidiOutClient` throws `MidiException` when the
  platform has no MIDI backend. `open`, `close` and `send` return the native
  result code, where 0 means success.
- Device ids are stable per platform (the CoreMIDI unique id on macOS, the
  port name on ALSA and WinMM). Output ids are not interchangeable with input
  ids.
- `captureHandle` is the native `le_midi*` an engine attaches. The engine's
  own handle class is a separate Dart type around that address.

## Testing

```sh
dart test
```

The tests inject fake bindings, so they do not need the native library.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
