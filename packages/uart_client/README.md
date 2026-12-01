# uart_client

Data client for the serial line between the Segno appliance and its console
board: the Pi's uart3 (`/dev/ttyAMA3`) to the board's Pico 2. `UartPedalIo`
is the operating-system boundary `pedal_repository`'s `UartPedalLink` runs
on: whether the device node is there, a raw 8N1 setup, and descriptors that
are opened, written, read and closed. `NativeUartPedalIo` implements it with
libc calls over `dart:ffi`. The app constructs it in `lib/app/run_segno.dart`
through `package:pedal_repository/system.dart` and passes it to the link.

## Usage

```dart
import 'package:uart_client/uart_client.dart';

Future<void> readBoard() async {
  const io = NativeUartPedalIo();
  const device = '/dev/ttyAMA3';
  if (!io.exists(device)) return;
  await io.configure(device, 115200);
  final fd = io.open(device, forWriting: false);
  if (fd < 0) return;
  final reader = await io.startReader(fd);
  reader.bytes.listen((chunk) => print(chunk));
  // Later: stop the reader before closing the descriptor it borrows.
  await reader.stop();
  io.close(fd);
}
```

## Notes

- `configure` sets exactly what `stty -F <device> <baud> cs8 -parenb
  -cstopb raw -echo -crtscts clocal min 0 time 1` set, through `termios`,
  so plugging a pedal in starts no process. On the appliance a `fork()` of
  the app stalls the real-time audio thread (#1367). The calls run on an
  isolate of their own, so a call stuck in the kernel cannot freeze the
  caller.
- Serial descriptors use libc `open`, `read`, `write` and `close`, because a
  serial line is not seekable and `File.open` rejects it.
- The reader borrows the descriptor and runs on its own isolate. The caller
  owns the descriptor and closes it after `stop` returns. The read buffer
  belongs to the calling isolate, so a killed reader never leaks it.
- The `termios` layout and constants are glibc's on Linux (aarch64 and
  x86_64). Linux only at run time.

## Testing

Pure Dart package:

```sh
dart test
```

The reader tests use a pipe. The `termios` tests run on Linux only, against
pseudo-terminals, and compare the result with what `stty` does.

## License

Part of [Segno](../../README.md), licensed under the GNU General Public License
v3.0 or later. See [LICENSE](../../LICENSE).
