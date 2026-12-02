import 'dart:async';
import 'dart:typed_data';

import 'package:uart_client/src/uart_pedal_io.dart';

/// One serial line, the console board's: its device node and rate, set up
/// and opened as a unit.
///
/// [configure] sets the line raw 8N1, [open] opens a descriptor for writing
/// and one for reading and starts the reader, and [close] stops the reader
/// and closes both. [bytes] carries what arrives while it is open, and
/// [write] sends. The caller decides when to retry; a port can be opened
/// again after [close].
class UartPort {
  /// The console board's line over the libc calls in `io`.
  new({required this._io});

  /// The Pi 5's uart3 (GPIO8/9), which reaches the console board's Pico 2
  /// UART0.
  static const _device = '/dev/ttyAMA3';

  /// The rate the board's firmware sets.
  static const _baud = 115200;

  final UartPedalIo _io;

  /// The device node, for the caller's log lines.
  String get device => _device;

  /// The line rate in baud, for the caller's log lines.
  int get baud => _baud;

  UartPedalReader? _reader;
  int _readFd = -1;
  int _writeFd = -1;

  /// Whether the device node is present.
  bool get present => _io.exists(_device);

  /// Sets the line raw 8N1 at [baud], without echo or flow control. Throws
  /// when the line cannot be set, or a [TimeoutException] when the calls do
  /// not return within 5 seconds.
  Future<void> configure() =>
      _io.configure(_device, _baud).timeout(const Duration(seconds: 5));

  /// Opens the write descriptor, then the read descriptor, then starts the
  /// reader on the second. Throws a [StateError] when a descriptor cannot be
  /// opened; whatever it opened before stays open until [close].
  Future<void> open() async {
    _writeFd = _io.open(_device, forWriting: true);
    if (_writeFd < 0) throw StateError('opening for writing failed');
    _readFd = _io.open(_device, forWriting: false);
    if (_readFd < 0) throw StateError('opening for reading failed');
    _reader = await _io.startReader(_readFd);
  }

  /// Whether [write] has a descriptor to write to: from the start of [open]
  /// to the start of [close].
  bool get writable => _writeFd >= 0;

  /// What arrives on the line, from the reader [open] started: chunks, read
  /// errors, and done when the reader stops on its own. Only valid between
  /// [open] and [close]; throws a [StateError] otherwise.
  Stream<Uint8List> get bytes =>
      (_reader ?? (throw StateError('the port is not open'))).bytes;

  /// Writes [data] and returns how many bytes the line accepted.
  int write(Uint8List data) => _io.write(_writeFd, data);

  /// Stops the reader, waiting for it to exit, then closes both
  /// descriptors. Releases whatever a failed [open] left open, and does
  /// nothing when nothing is open.
  Future<void> close() async {
    final reader = _reader;
    final readFd = _readFd;
    final writeFd = _writeFd;
    _reader = null;
    _readFd = -1;
    _writeFd = -1;
    // stop() confirms actual isolate exit, not merely a kill request.
    await reader?.stop();
    if (readFd >= 0) _io.close(readFd);
    if (writeFd >= 0) _io.close(writeFd);
  }
}
