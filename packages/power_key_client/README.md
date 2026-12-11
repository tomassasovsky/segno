# power_key_client

Data client for the Segno console's rear power button: the Pi 5's
`pwr_button` evdev node. `openPowerKeySource` opens an `EvdevPowerKeySource`
on the console and nothing elsewhere; the source reports each short press of
`KEY_POWER` on `presses`. The app opens it in `lib/app/run_segno.dart`
through `package:console_services_repository/system.dart` and passes it to
`ConsoleServicesRepository`, whose presses the power host answers with
Power options.

## Usage

```dart
import 'package:power_key_client/power_key_client.dart';

Future<void> watchPowerButton() async {
  final source = openPowerKeySource(
    appliance: true,
    warn: print,
    error: (message, {error, stack}) => print('$message: $error'),
  );
  if (source == null) return;
  source.presses.listen((_) => print('power pressed'));
  // Later: release the grab and the reader isolate.
  await source.close();
}
```

## Notes

- The reader runs on an isolate of its own, because `read` on the node
  blocks. It uses libc `open`, `read`, `ioctl` and `close` over `dart:ffi`.
- It takes the node at `/dev/input/by-path/platform-pwr_button-event`, or
  else the `/dev/input/event*` node whose name (`EVIOCGNAME`) is
  `pwr_button`. A console without either is silent, not an error.
- `EVIOCGRAB` takes the node for this process alone. When the grab fails
  the reader says so and keeps listening.
- Only a key down is a press; its release and its auto-repeat are not.
- Construct it on the main screen only. The readout screen has no power
  button to answer.
- Linux only at run time: the `input_event` layout and the ioctl numbers are
  Linux's on a 64-bit host.

## Testing

Pure Dart package:

```sh
dart test
```

The tests point the reader at a file of `input_event` records in a
temporary directory.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
