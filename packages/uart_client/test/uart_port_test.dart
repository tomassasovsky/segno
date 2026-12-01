import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:uart_client/uart_client.dart';

/// Records the calls a [UartPort] makes, with descriptors that are plain
/// numbers.
class _FakeIo implements UartPedalIo {
  bool present = true;
  Completer<void>? configuring;
  int writeFd = 3;
  int readFd = 4;
  final calls = <String>[];
  final reader = _FakeReader();

  @override
  bool exists(String device) {
    calls.add('exists $device');
    return present;
  }

  @override
  Future<void> configure(String device, int baud) {
    calls.add('configure $device $baud');
    return configuring?.future ?? Future.value();
  }

  @override
  int open(String device, {required bool forWriting}) {
    calls.add('open ${forWriting ? 'write' : 'read'}');
    return forWriting ? writeFd : readFd;
  }

  @override
  int write(int fd, Uint8List bytes) {
    calls.add('write $fd ${bytes.length}');
    return bytes.length;
  }

  @override
  void close(int fd) => calls.add('close $fd');

  /// How many readers were started.
  int readers = 0;

  @override
  Future<UartPedalReader> startReader(int fd) async {
    calls.add('reader $fd');
    readers++;
    return reader;
  }
}

class _FakeReader implements UartPedalReader {
  final chunks = StreamController<Uint8List>();
  int stops = 0;

  @override
  Stream<Uint8List> get bytes => chunks.stream;

  @override
  Future<void> stop() async => stops++;
}

void main() {
  late _FakeIo io;

  setUp(() => io = _FakeIo());

  test('is the console board line', () {
    final port = UartPort(io: io);
    expect(port.device, '/dev/ttyAMA3');
    expect(port.baud, 115200);
  });

  test('asks whether its device node is present', () {
    final port = UartPort(io: io);
    expect(port.present, isTrue);
    io.present = false;
    expect(port.present, isFalse);
    expect(io.calls, ['exists /dev/ttyAMA3', 'exists /dev/ttyAMA3']);
  });

  test('configures its line at its rate', () async {
    await UartPort(io: io).configure();
    expect(io.calls, ['configure /dev/ttyAMA3 115200']);
  });

  test('gives up on a configure that does not return in 5 seconds', () {
    fakeAsync((async) {
      io.configuring = Completer<void>();
      Object? failure;
      unawaited(
        UartPort(io: io).configure().catchError((Object e) => failure = e),
      );

      async.elapse(const Duration(milliseconds: 4999));
      expect(failure, isNull);
      async.elapse(const Duration(milliseconds: 1));
      expect(failure, isA<TimeoutException>());
    });
  });

  test('opens for writing, then reading, then starts the reader, and is '
      'writable and reads from then on', () async {
    final port = UartPort(io: io);
    expect(port.writable, isFalse);

    await port.open();

    expect(io.calls, ['open write', 'open read', 'reader 4']);
    expect(port.writable, isTrue);
    expect(port.write(Uint8List.fromList([1, 2, 3])), 3);
    expect(io.calls.last, 'write 3 3');
    final first = port.bytes.first;
    io.reader.chunks.add(Uint8List.fromList([9]));
    expect(await first, [9]);
  });

  test('close stops the reader, then closes both descriptors', () async {
    final port = UartPort(io: io);
    await port.open();
    io.calls.clear();

    final closing = port.close();
    expect(port.writable, isFalse, reason: 'not writable once close starts');
    await closing;

    expect(io.reader.stops, 1);
    expect(io.calls, ['close 4', 'close 3']);
  });

  test('opens again after a close, with fresh descriptors and a second '
      'reader', () async {
    final port = UartPort(io: io);
    await port.open();
    await port.close();
    io
      ..writeFd = 5
      ..readFd = 6
      ..calls.clear();

    await port.open();

    expect(io.calls, ['open write', 'open read', 'reader 6']);
    expect(port.writable, isTrue);
    expect(io.readers, 2);
    port.write(Uint8List.fromList([1]));
    expect(io.calls.last, 'write 5 1');
  });

  test('has no bytes before it is opened', () {
    expect(() => UartPort(io: io).bytes, throwsStateError);
  });

  test('close with nothing open does nothing', () async {
    await UartPort(io: io).close();
    expect(io.calls, isEmpty);
  });

  test('a write descriptor that does not open is reported', () async {
    io.writeFd = -1;
    final port = UartPort(io: io);
    await expectLater(
      port.open(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'opening for writing failed',
        ),
      ),
    );
    expect(io.calls, ['open write']);
  });

  test('a read descriptor that does not open leaves the write descriptor '
      'for close', () async {
    io.readFd = -1;
    final port = UartPort(io: io);
    await expectLater(
      port.open(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'opening for reading failed',
        ),
      ),
    );
    expect(port.writable, isTrue);
    io.calls.clear();

    await port.close();

    expect(io.calls, ['close 3']);
    expect(io.reader.stops, 0);
  });
}
