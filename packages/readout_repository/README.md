# readout_repository

The 7" readout on the Track display, both ends of it. The main screen's
`ReadoutRepository` shows and hides the readout and sends it what it draws:
the `PerformanceReadout` (the selected track, every track, the beat and
bar, the count-in and the song section's countdown, the power face, the
`ReadoutViews` the player chose, the `ReadoutTuner`, the foot mode's
`ReadoutPedals` and the `ReadoutLevels`), the waveform frames, and the touch
calibration targets. It hears back the touches and the calibration taps.
The readout screen's `ReadoutScreenRepository` receives the same: frames
merged onto the one before, readouts decoded, and a hide that drops what the
readout held.

The models are this package's own. They use `audio_values` for track states
and record timing, and carry their own `ReadoutSavingStep`,
`ReadoutCaptureCount` and `ReadoutModeTone`, which the app maps its power
step, capture count and foot mode onto by name. Each model's `toMap` and
`fromMap` is the wire format; both engines run the same build, so this one
schema is the contract.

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
  final touches = readout.activity.listen((_) => print('touched'));
  if (await readout.open()) {
    await readout.pushReadout(const PerformanceReadout(mode: 'fade'));
  }
  await touches.cancel();
}
```

## Notes

- Each of the main end's single callbacks is a stream. The link's callback
  is set while the stream has a listener and cleared when the last one
  cancels, and every stream delivers synchronously.
- A readout field that does not decode falls back to its default; a view,
  pedal or meter that does not decode is dropped.

## Testing

Pure Dart package:

```sh
dart test
```

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
