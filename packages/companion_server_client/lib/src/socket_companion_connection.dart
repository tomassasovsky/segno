import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/src/companion_requests.dart';
import 'package:companion_server_client/src/metered_socket.dart';

/// How long the device may say nothing, and how long its socket may take no
/// frame. Either way it is gone.
const Duration _silenceLimit = Duration(seconds: 6);

/// How long the socket may take for what is left when the link ends.
const Duration _drainLimit = Duration(seconds: 1);

/// The [CompanionConnection] over a WebSocket.
class SocketCompanionConnection implements CompanionConnection {
  /// Creates a [SocketCompanionConnection] over [_webSocket], which is open and
  /// speaks over [_socket].
  new(
    this._webSocket,
    this._socket, {
    required this.deviceId,
    required this._onError,
  }) {
    _frames
      ..onPause = _full
      ..onResume = _drained;
    _socket.done.ignore();
    // It can close only when the last frame has left it.
    _webSocket
        .addStream(_frames.stream)
        .whenComplete(_webSocket.close)
        .ignore();
    // It has no errors: whatever breaks it ends it.
    _hearing = _webSocket.listen(_hear, onDone: cut)..pause();
    _messages
      ..onListen = _resume
      ..onPause = _pause
      ..onResume = _resume;
    _restartSilence();
  }

  final WebSocket _webSocket;
  // The WebSocket alone cannot be cut: its close waits for the other side.
  final MeteredSocket _socket;
  final void Function(Object error, StackTrace stackTrace) _onError;

  @override
  final String deviceId;

  late final StreamSubscription<Object?> _hearing;
  final StreamController<ClientMessage> _messages = StreamController(
    sync: true,
  );
  // All that is said goes through here, so that the answers to the clock pass
  // between the messages of [sendAll].
  final StreamController<String> _frames = StreamController(sync: true);
  StreamSubscription<ServerMessage>? _source;
  final Completer<void> _saidAll = Completer();
  final Completer<void> _ended = Completer();
  Timer? _silence;
  Timer? _stall;
  bool _isLeaving = false;
  bool _hasSpoken = false;
  // The last clock message that waits for an answer, and when it came.
  ({ClockAsk ask, int at})? _asked;

  /// Done when the link has ended.
  Future<void> get done => _ended.future;

  @override
  Stream<ClientMessage> get messages => _messages.stream;

  @override
  Future<void> sendAll(Stream<ServerMessage> messages) {
    if (_isLeaving) {
      messages.listen(null).cancel().ignore();
      return Future.value();
    }
    _source = messages.listen(
      _say,
      onError: (Object error, StackTrace stackTrace) {
        _onError(error, stackTrace);
        close().ignore();
      },
      onDone: _finish,
    );
    if (_frames.isPaused) _source?.pause();
    return _saidAll.future;
  }

  @override
  Future<void> close() async {
    _leave();
    await _ended.future.timeout(_drainLimit, onTimeout: cut);
  }

  /// Ends the link now, whatever is on its way.
  void cut() {
    if (_ended.isCompleted) return;
    _ended.complete();
    _leave();
    _socket.destroy();
  }

  void _leave() {
    if (_isLeaving) return;
    _isLeaving = true;
    _silence?.cancel();
    _stall?.cancel();
    _source?.cancel().ignore();
    _finish();
    unawaited(_messages.close());
    unawaited(_frames.close());
    // It still listens, for the device's own close: a socket that is cut with
    // something unread loses what was just sent.
    while (_hearing.isPaused) {
      _hearing.resume();
    }
  }

  void _finish() {
    if (!_saidAll.isCompleted) _saidAll.complete();
  }

  void _hear(Object? frame) {
    // Before anything else: this is the moment the device gets back.
    final at = Timeline.now;
    _socket.heard();
    if (_isLeaving) return;
    _restartSilence();
    final ClientMessage message;
    try {
      message = CompanionCodec.decodeClient(_textOf(frame));
    } on CompanionFormatException {
      _frames.add(CompanionCodec.encode(const ServerBye(ByeReason.badMessage)));
      close().ignore();
      return;
    }
    if (message is! ClockAsk) return _messages.add(message);
    _asked = (ask: message, at: at);
    _answerClock();
  }

  static String _textOf(Object? frame) {
    if (frame is! String) throw const CompanionFormatException('binary');
    // The codec counts characters, and one has up to three bytes.
    if (frame.length * 3 > kMaxClientFrameBytes &&
        utf8.encode(frame).length > kMaxClientFrameBytes) {
      throw const CompanionFormatException('length');
    }
    return frame;
  }

  void _say(ServerMessage message) {
    try {
      _frames.add(CompanionCodec.encode(message));
    } on Object catch (error, stackTrace) {
      // The device would go on without it and show something else.
      _onError(error, stackTrace);
      close().ignore();
      return;
    }
    if (_hasSpoken) return;
    // The first word is the console's own.
    _hasSpoken = true;
    _answerClock();
  }

  void _answerClock() {
    final asked = _asked;
    // One that waits says so: `t3` is when it leaves.
    if (asked == null || !_hasSpoken || _frames.isPaused) return;
    _asked = null;
    _frames.add(
      CompanionCodec.encode(
        ClockReply(t1: asked.ask.t1, t2: asked.at, t3: Timeline.now),
      ),
    );
  }

  void _full() {
    _source?.pause();
    if (!_isLeaving) _stall = Timer(_silenceLimit, cut);
  }

  void _drained() {
    _stall?.cancel();
    if (_isLeaving) return;
    _answerClock();
    _source?.resume();
  }

  void _pause() {
    if (_isLeaving) return;
    _silence?.cancel();
    _hearing.pause();
  }

  void _resume() {
    if (_isLeaving) return;
    _restartSilence();
    _hearing.resume();
  }

  void _restartSilence() {
    _silence?.cancel();
    _silence = Timer(_silenceLimit, cut);
  }
}
