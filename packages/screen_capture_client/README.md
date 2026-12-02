# screen_capture_client

Data client for `segno-capture`'s side of the console (#1555). The tool sends
the app SIGUSR1, and each of the console's two screens answers with a PNG of
what it last drew, written into `/data/capture`. `screenCaptureRequests` is
the signal, watched only on the console, and `saveScreenCapture` is the
write. The app constructs both in `lib/app/run_segno.dart` through
`package:console_services_repository/system.dart` and passes them to
`ConsoleServicesRepository`, which the app's screen capture cubit writes
through; its `ScreenCapture` widget renders the PNG.

## Usage

```dart
import 'package:screen_capture_client/screen_capture_client.dart';

void answerCaptures(List<int> Function() renderPng) {
  screenCaptureRequests(appliance: true).listen((_) async {
    final path = await saveScreenCapture(
      screen: 'main',
      at: DateTime.now(),
      png: renderPng(),
    );
    print('wrote $path');
  });
}
```

## Notes

- A capture is named `<screen>-<UTC time>.png`, so the names of one screen
  sort by time. It is written under a `.part` name and renamed, so a reader
  waiting for `<screen>-*.png` never sees a half-written file.
- Each save keeps the new capture and the newest four other captures of the
  same screen, and deletes that screen's leftover `.part` files. The new
  capture is kept even when a clock set back sorts it first.
- Watching SIGUSR1 replaces its default action, which ends the process, for
  the whole process. Both screens run in one process, and the Dart VM
  delivers the signal to every isolate that watches it, so one SIGUSR1
  reaches both. Off the console nothing is watched.
- Callers write one capture of a screen at a time.

## Testing

Pure Dart package:

```sh
dart test
```

The tests write into a temporary directory, and one sends the test process
SIGUSR1.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
