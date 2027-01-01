import 'dart:async';
import 'dart:io';

/// The Wi-Fi between the app and a console on this machine. It can lose every
/// connection, and it can hold what was sent back for a while, as a real one
/// does: nothing says so to either end.
class FlakyNetwork {
  new _(this._entrance, this._consolePort) {
    _entrance.listen(_join);
  }

  /// A network that leads to [consolePort].
  static Future<FlakyNetwork> to(int consolePort) async => FlakyNetwork._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    consolePort,
  );

  final ServerSocket _entrance;
  final int _consolePort;
  final Set<_Wire> _wires = {};

  /// How many bytes the console still sends before every connection is lost.
  int? cutAfter;

  /// Where the app reaches the console.
  int get port => _entrance.port;

  /// Whether every new connection is lost at once.
  bool isDown = false;

  /// How many connections there are.
  int get wires => _wires.length;

  Future<void> _join(Socket app) async {
    if (isDown) return app.destroy();
    final Socket console;
    try {
      console = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _consolePort,
      );
      // A console that closes meanwhile gives a plain [OSError].
    } on Object {
      return app.destroy();
    }
    if (isDown) {
      app.destroy();
      return console.destroy();
    }
    final wire = _Wire(app, console, onBytes: _count);
    _wires.add(wire);
    unawaited(wire.ended.then((_) => _wires.remove(wire)));
  }

  void _count(int bytes) {
    final left = cutAfter;
    if (left == null) return;
    cutAfter = left - bytes;
    if (left <= bytes) cut();
  }

  /// Loses every connection.
  void cut() {
    cutAfter = null;
    for (final wire in [..._wires]) {
      wire.cut();
    }
  }

  /// Holds everything back that goes over the connections of now, until
  /// [release]. New ones work.
  void stall() {
    for (final wire in _wires) {
      wire.stall();
    }
  }

  /// Delivers what [stall] held back, in its order.
  void release() {
    for (final wire in _wires) {
      wire.release();
    }
  }

  Future<void> close() async {
    isDown = true;
    cut();
    await _entrance.close();
  }
}

class _Wire {
  new(this._app, this._console, {required void Function(int bytes) onBytes}) {
    for (final socket in [_app, _console]) {
      socket
        ..setOption(SocketOption.tcpNoDelay, true)
        ..done.ignore();
    }
    _ways = [
      _app.listen(
        _console.add,
        onError: (_) => cut(),
        onDone: () => unawaited(_console.close()),
      ),
      _console.listen(
        (bytes) {
          _app.add(bytes);
          onBytes(bytes.length);
        },
        onError: (_) => cut(),
        // The app still gets what is on its way.
        onDone: () => _app.close().whenComplete(cut).ignore(),
      ),
    ];
  }

  final Socket _app;
  final Socket _console;
  late final List<StreamSubscription<void>> _ways;
  final Completer<void> _ended = Completer();

  Future<void> get ended => _ended.future;

  void stall() {
    for (final way in _ways) {
      way.pause();
    }
  }

  void release() {
    for (final way in _ways) {
      if (way.isPaused) way.resume();
    }
  }

  void cut() {
    if (_ended.isCompleted) return;
    _ended.complete();
    _app.destroy();
    _console.destroy();
  }
}
