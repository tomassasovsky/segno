/// Data client for the Segno console board's link UART.
///
/// `UartPedalIo` is the operating-system boundary the pedal link runs on:
/// whether the device node is there, a raw 8N1 setup through `termios`,
/// descriptors opened, written and closed with libc, and a reader on an
/// isolate of its own. `NativeUartPedalIo` is the Linux implementation.
/// `UartPort` holds one line over it (the console board's
/// `/dev/ttyAMA3` at 115200 baud by default): the composition root builds it
/// and passes it to `pedal_repository`'s `UartPedalLink`. Starting
/// no process matters: on the appliance a `fork()` of the app stalls the
/// real-time audio thread (#1367), and a pedal can be plugged in mid-take.
library;

export 'src/uart_pedal_io.dart'
    show NativeUartPedalIo, UartPedalIo, UartPedalReader;
export 'src/uart_port.dart' show UartPort, kConsoleBoardBaud, kConsoleBoardUart;
