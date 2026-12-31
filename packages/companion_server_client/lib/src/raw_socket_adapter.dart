import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

/// How long a device may take for the last bytes of a connection that the
/// console ends. As for a chunk of a take.
const Duration _lastBytesLimit = Duration(seconds: 10);

/// The [Socket] that an HTTP server needs, over a [RawSocket].
///
/// `dart:io` has its own, but gives it only for a connection that it accepts
/// itself. The server has to hold the [RawSocket] from the first moment: that
/// is the one that can be closed before the device has said who it is.
///
/// It reads and sends no more than the other side takes: while a device is
/// slow, the stream of [addStream] is paused.
///
/// A connection that ends goes on until the device has its last encrypted
/// bytes, or for 10 s at most.
class RawSocketAdapter extends Stream<Uint8List> implements Socket {
  /// Creates a [RawSocketAdapter] over [_raw], which nobody listens to yet.
  /// For an encrypted one, [under] is the connection that was accepted.
  new(this._raw, {RawSocket? under}) : _under = under ?? _raw {
    _incoming
      ..onListen = _read
      ..onResume = _read
      ..onPause = _stopReading
      ..onCancel = _shutReading;
    _raw
      ..readEventsEnabled = false
      ..writeEventsEnabled = false
      ..listen(_handle, onError: _fail, onDone: _end, cancelOnError: true);
  }

  final RawSocket _raw;
  final RawSocket _under;
  final StreamController<Uint8List> _incoming = StreamController(sync: true);
  late final _Outgoing _outgoing = _Outgoing(_raw, cut: _cut);
  late final IOSink _sink = IOSink(_outgoing);

  void _read() => _raw.readEventsEnabled = true;

  void _stopReading() => _raw.readEventsEnabled = false;

  void _shutReading() => _raw.shutdown(SocketDirection.receive);

  void _handle(RawSocketEvent event) {
    switch (event) {
      case RawSocketEvent.read:
        final chunk = _raw.read();
        if (chunk != null && !_incoming.isClosed) _incoming.add(chunk);
      case RawSocketEvent.write:
        _outgoing.write();
      case RawSocketEvent.readClosed:
        unawaited(_incoming.close());
      case RawSocketEvent.closed:
        // [_end] comes next.
        break;
    }
  }

  void _fail(Object error, StackTrace stackTrace) {
    _outgoing.stop(error, stackTrace);
    if (!_incoming.isClosed) _incoming.addError(error, stackTrace);
    unawaited(_incoming.close());
  }

  /// Closes the connection. An encrypted one waits until the device takes what
  /// it still has to send, which one that reads nothing never does.
  void _cut() {
    final limit = Timer(_lastBytesLimit, () => unawaited(_under.close()));
    unawaited(_raw.close().whenComplete(limit.cancel));
  }

  // It sends nothing more before anybody hears of the end: who then says a last
  // word to an encrypted connection would make it throw.
  void _end() {
    _outgoing.stop();
    unawaited(_incoming.close());
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _incoming.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  void add(List<int> data) => _sink.add(data);

  @override
  Future<void> addStream(Stream<List<int>> stream) => _sink.addStream(stream);

  @override
  Future<void> flush() => _sink.flush();

  @override
  Future<void> close() => _sink.close();

  @override
  Future<void> get done => _sink.done;

  @override
  void destroy() {
    _end();
    _cut();
  }

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _raw.setOption(option, enabled);

  @override
  InternetAddress get address => _raw.address;

  @override
  int get port => _raw.port;

  @override
  InternetAddress get remoteAddress => _raw.remoteAddress;

  @override
  int get remotePort => _raw.remotePort;

  // An HTTP server and a WebSocket use no more of it.
  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Sends one stream after another into [_raw], as fast as it takes them.
class _Outgoing implements StreamConsumer<List<int>> {
  new(this._raw, {required this._cut});

  final RawSocket _raw;
  final void Function() _cut;
  StreamSubscription<List<int>>? _source;
  Completer<void>? _sending;
  List<int> _chunk = const [];
  int _sent = 0;
  bool _isStopped = false;

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    if (_isStopped) return Future.value();
    final sending = _sending = Completer();
    _source = stream.listen(
      (chunk) {
        _chunk = chunk;
        _sent = 0;
        write();
      },
      onError: (Object error, StackTrace stackTrace) {
        // Half of something was sent, so nothing can follow it.
        stop(error, stackTrace);
        _cut();
      },
      onDone: _finish,
      cancelOnError: true,
    );
    return sending.future;
  }

  /// Sends what is left of the chunk, or as much as there is room for.
  void write() {
    final source = _source;
    if (source == null) return;
    _sent += _raw.write(_chunk, _sent);
    if (_sent < _chunk.length) {
      if (!source.isPaused) source.pause();
      _raw.writeEventsEnabled = true;
    } else if (source.isPaused) {
      source.resume();
    }
  }

  /// Nothing more can be sent, because of [error] if there is one.
  void stop([Object? error, StackTrace? stackTrace]) {
    _isStopped = true;
    _source?.cancel().ignore();
    _finish(error, stackTrace);
  }

  void _finish([Object? error, StackTrace? stackTrace]) {
    final sending = _sending;
    _source = null;
    _sending = null;
    _chunk = const [];
    if (error == null) {
      sending?.complete();
    } else {
      sending?.completeError(error, stackTrace);
    }
  }

  @override
  Future<void> close() async => _raw.shutdown(SocketDirection.send);
}
