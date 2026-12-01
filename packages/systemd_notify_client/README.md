# systemd_notify_client

Data client for systemd's service notification socket. `segno.service` is
`Type=notify`: the app says `READY=1` once its main screen draws, and then
sends the heartbeat `segno-mark-good` judges an update by (#976).
`systemdNotifyFromEnvironment` returns a `SystemdNotify` that sends one
datagram to the socket `NOTIFY_SOCKET` names, or null where systemd is not
listening. The app constructs it in `lib/app/run_segno.dart` through
`package:console_services_repository/system.dart` and passes it to
`ConsoleServicesRepository`, which the app's `BootReadiness` sends through.
`BootReadiness` decides what to send and when.

## Usage

```dart
import 'dart:io';

import 'package:systemd_notify_client/systemd_notify_client.dart';

void sayReady() {
  final notify = systemdNotifyFromEnvironment(Platform.environment);
  if (notify == null) return;
  final sent = notify('READY=1\nSTATUS=alive 0 readout none audio ok');
  if (!sent) print('systemd did not take it');
}
```

## Notes

- `UnixDatagramNotifier` speaks the protocol itself, with libc `socket`,
  `sendto` and `close` over `dart:ffi`, rather than linking
  `libsystemd.so.0`: nothing in the image names that library as a
  dependency. systemd documents the protocol as stable and meant to be
  reimplemented (`sd_notify(3)`).
- `NOTIFY_SOCKET` is a filesystem path or, with a leading `@`, a name in the
  abstract namespace. A path longer than `sockaddr_un` holds, or a socket
  nobody listens on, reads as not sent; nothing throws.
- Linux only: the constants and the `sockaddr_un` layout are Linux's.
  Elsewhere, and without `NOTIFY_SOCKET`, the factory returns null.

## Testing

Pure Dart package:

```sh
dart test
```

The socket tests run on Linux only. A `python3` socket stands in for
systemd's end, so they need `python3` on the path.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
