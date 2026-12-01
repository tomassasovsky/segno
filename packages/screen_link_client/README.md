# screen_link_client

Data client for the screen link between the Segno console's two Flutter
engines. ivi-homescreen runs the main screen and the 7" readout on the Track
display as two engines in one process: two isolate groups in one Dart VM.
They share no objects, but they share the VM's isolate name registry, so each
end publishes a `SendPort` under a fixed name (`dart:ui`'s
`IsolateNameServer`, behind `PortDirectory`) and looks the other's up.

- `ScreenLinkMain` is the main screen's end (`MainScreenLink`): it shows and
  hides the readout, pushes waveform frames and readout maps that the readout
  acknowledges, draws calibration targets, says refusals, and answers
  `ping` for the boot health gate (#976). `NoopMainScreenLink` is the link to
  no readout, on the macOS dev host.
- `ReadoutScreenLink` is the readout's end: it announces itself, reports what
  arrives on streams, acknowledges each frame and readout once its listeners
  have it, and sends touches, commands and calibration taps back.

Everything crosses as the wire's plain maps (`ScreenLinkOp` names each
message). What the maps mean belongs to `readout_repository`, which encodes
and decodes them. The app constructs both ends in `lib/app/run_segno.dart`
through `package:readout_repository/system.dart`.

## Usage

```dart
import 'package:screen_link_client/screen_link_client.dart';

Future<void> showReadout() async {
  final link = ScreenLinkMain();
  if (!await link.open()) return;
  await link.pushReadout({'tempoBpm': 120.0, 'tsNum': 4, 'tsDen': 4});
}

void runReadoutEnd() {
  final link = ReadoutScreenLink()..start();
  link.readouts.listen((readout) => print(readout['tempoBpm']));
}
```

## Notes

- A message between engines may hold only null, booleans, numbers, strings,
  plain lists and maps, `TransferableTypedData` and `SendPort`s.
  `sendableCopy` rebuilds a map as plain literals; waveform peaks cross as
  bytes (`packSamples`, `unpackSamples`).
- The main end sends the peaks only when they change and a readout map only
  when it differs from the last one acknowledged. An announcement from the
  readout means it holds nothing, so both diffs drop and every pending ack
  fails.
- A push that is never acknowledged completes with an error, so the caller
  sends it again.
- Flutter SDK package only for `dart:ui`'s `IsolateNameServer`.

## Testing

```sh
flutter test
```

The tests run both ends in the test isolate over real ports, with a port
directory of their own.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
