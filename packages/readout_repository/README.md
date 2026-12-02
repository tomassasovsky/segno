# readout_repository

The 7" readout on the Track display, both ends of it. The main screen's
`ReadoutRepository` shows and hides the readout and sends it what it draws:
the `PerformanceReadout` (the selected track, the tempo, the Loop panel's
length and record timing, the power face), the waveform frames, and the
touch calibration targets. It hears back the touches, the `ReadoutCommand`s
a player makes on the Loop panel, and the calibration taps, and it says a
`ReadoutRefusal` back. The readout screen's `ReadoutScreenRepository`
receives the same: frames merged onto the one before, readouts decoded, and
a hide that drops what the readout held.

The models are this package's own. They use `audio_values` for track states
and record timing, and carry their own `ReadoutSavingStep`,
`ReadoutTempoFollow` and `ReadoutCaptureCount`, which the app maps its power
step, tempo follow state and capture count onto by name. Each model's
`toMap` and `fromMap` is the wire format; both engines run the same build, so
this one schema is the contract.

The data client is `screen_link_client`. The app constructs both ends in
`lib/app/run_segno.dart` through `package:readout_repository/system.dart`,
which nothing else imports.

## Usage

```dart
import 'package:readout_repository/readout_repository.dart';
import 'package:readout_repository/system.dart';

Future<void> drawOnTheTrackDisplay(PortDirectory directory) async {
  final readout = ReadoutRepository(
    link: ScreenLinkMain(directory: directory),
  );
  final commands = readout.commands.listen(print);
  if (await readout.open()) {
    await readout.pushReadout(const PerformanceReadout(tempoBpm: 120));
  }
  await commands.cancel();
}
```

## Notes

- Each of the main end's single callbacks is a stream. The link's callback
  is set while the stream has a listener and cleared when the last one
  cancels, and every stream delivers synchronously.
- A command map that does not decode is dropped, as is a refusal name this
  build does not know.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
