# uart_client

Data client for the serial line between the Segno appliance and its console
board: the Pi's uart3 (`/dev/ttyAMA3`) to the board's Pico 2. `UartPort` is
that line: its device node and rate (`/dev/ttyAMA3` at 115200 baud by
default), whether the node is there, a raw 8N1 setup, a descriptor for
writing and one for reading, the reader, and their close. It runs on
`UartPedalIo`, whose `NativeUartPedalIo` makes the libc calls over
`dart:ffi`. The app builds the port in `lib/app/run_segno.dart` through
`package:pedal_repository/system.dart` and passes it to `UartPedalLink`,
which keeps the frame codec, the retry schedule and the log lines.

## Usage

```dart
import 'dart:typed_data';

import 'package:uart_client/uart_client.dart';

Future<void> readBoard() async {
  final port = UartPort(io: const NativeUartPedalIo());
  if (!port.present) return;
  await port.configure();
  await port.open();
  port.bytes.listen(print);
  port.write(Uint8List.fromList([0x55]));
  // Later: close() stops the reader, then closes both descriptors.
  await port.close();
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
