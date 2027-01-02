import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/src/companion_console.dart';
import 'package:companion_server_client/companion_server_client.dart';

/// The session of one connected device: what it is told, and the commands it
/// gives.
///
/// The socket asks for each message, and only then is it built. So a device
/// that reads slowly gets fewer and newer ones, and none pile up here.
class DeviceLink {
  /// Creates a [DeviceLink]. [_onGreeted] is called when the device said who it
  /// is in the right version. [_now] is the console's time, in µs.
  new({
    required this._connection,
    required this._console,
    required this._welcome,
    required this._now,
    required this._onGreeted,
    required this._log,
  });

  static const Duration _helloWithin = Duration(seconds: 3);
  static const Duration _drainWithin = Duration(seconds: 1);

  /// The least time between two rounds of messages.
  static const Duration _pace = Duration(milliseconds: 33);

  static const Duration _hitWithin = Duration(milliseconds: 250);
  static const Duration _commandWithin = Duration(seconds: 1);

  /// The most commands that run or whose results the socket did not take yet.
  static const int _maxPending = 64;

  /// The most changes this link can take back.
  static const int _maxUndo = 40;

  final CompanionConnection _connection;
  final CompanionConsole _console;
  final Welcome _welcome;
  final int Function() _now;
  final void Function(DeviceLink link) _onGreeted;
  final void Function(String message) _log;

  ClientHello? _hello;
  Watch _watch = const Watch(CompanionPage.none);
  bool _wantsShelf = false;

  StreamSubscription<ClientMessage>? _messages;
  Timer? _helloTimer;
  Timer? _drainTimer;
  Completer<void>? _bell;
  final Completer<void> _cut = Completer();
  final Completer<void> _done = Completer();
  bool _ended = false;
  ByeReason? _bye;

  // What waits for the socket.
  bool _hasNews = false;
  bool _viewChanged = false;
  bool _wavesDue = false;
  List<Result> _results = [];
  Anchors? _anchors;
  LiveLevels? _levels;

  // What the device has.
  int? _sentRevision;
  Map<String, StateValue> _sent = const {};
  final Map<int, Wave> _sentWaves = {};
  LiveLevels? _sentLevels;

  int _pending = 0;

  /// The keys that take a change back, oldest first, each with the session
  /// it was made in.
  final Map<String, int> _undoKeys = {};

  /// The device.
  String get deviceId => _connection.deviceId;

  /// Whether the device said who it is and the link goes on.
  bool get isOnline => _hello != null && !_ended;

  /// Whether the device shows levels.
  bool get showsLevels => switch (_watch.page) {
    CompanionPage.mix || CompanionPage.sounds => true,
    _ => false,
  };

  /// Runs the session to its end. It never fails.
  Future<void> run() async {
    _helloTimer = Timer(_helloWithin, () => end(ByeReason.badMessage));
    try {
      _messages = _connection.messages.listen(
        _read,
        onError: (Object _) => end(ByeReason.badMessage),
        onDone: end,
      );
      // A socket that takes nothing keeps the stream open, so this does not
      // wait for it.
      await Future.any([_connection.sendAll(_outgoing()), _cut.future]);
    } on Object catch (error) {
      _log('companion: a link broke: $error');
    }
    unawaited(end());
    _drainTimer?.cancel();
    try {
      await _connection.close();
    } on Object catch (error) {
      _log('companion: a link did not close: $error');
    }
    _messages?.cancel().ignore();
    _done.complete();
  }

  /// Runs no more commands, says goodbye with [reason] when there is one, and
  /// completes when the link is closed.
  Future<void> end([ByeReason? reason]) {
    if (!_ended) {
      _ended = true;
      _bye = reason;
      _helloTimer?.cancel();
      _drainTimer = Timer(_drainWithin, _cut.complete);
      _ring();
    }
    return _done.future;
  }

  /// The console's state may have changed.
  void changed() {
    _viewChanged = true;
    _ring();
  }

  /// The playheads are at [anchors].
  void moved(Anchors anchors) {
    _anchors = anchors;
    _ring();
  }

  /// The levels rose to [levels] since the last ones.
  void heard(LiveLevels levels) {
    _levels = switch (_levels) {
      null => levels,
      final waiting => _loudest(waiting, levels),
    };
    _ring();
  }

  /// It is time to look for new pictures of the loops.
  void drawWaves() {
    if (_watch.page != CompanionPage.mix) return;
    _wavesDue = true;
    _ring();
  }

  // What the device says.

  void _read(ClientMessage message) {
    if (_ended) return;
    switch (message) {
      case ClientHello() when _hello == null:
        _greet(message);
      case Watch() when _hello != null:
        _show(message);
      case Do() when _hello != null:
        unawaited(_run(message));
      case ClockAsk():
        // The server answered it.
        break;
      case ClientBye():
        unawaited(end());
      case ClientHello() || Watch() || Do():
        unawaited(end(ByeReason.badMessage));
    }
  }

  void _greet(ClientHello hello) {
    if (hello.protocol != _welcome.protocol) {
      unawaited(end(ByeReason.wrongVersion));
      return;
    }
    _helloTimer?.cancel();
    _hello = hello;
    _onGreeted(this);
    _ring();
  }

  void _show(Watch watch) {
    // The page just opened: its levels go out whatever the last ones were.
    if (watch.page != _watch.page) _sentLevels = null;
    _watch = watch;
    if (!showsLevels) _levels = null;
    // Pedals are added on both: Edit is part of Takes.
    if (watch.page case CompanionPage.sounds || CompanionPage.takes) {
      _wantsShelf = true;
    }
    drawWaves();
    changed();
  }

  Future<void> _run(Do message) async {
    _pending++;
    _throttle();
    var answer = _refusalOf(message);
    if (answer == null) {
      try {
        // Nothing is awaited before this, so commands start in their order.
        answer = await _console.run(message.command, deviceId: deviceId);
      } on Object catch (error) {
        _log('companion: ${message.command.kind} failed: $error');
        answer = const .failed();
      }
      _keepUndo(message, answer);
    }
    _results.add(Result(id: message.id, answer: answer));
    changed();
  }

  CommandAnswer? _refusalOf(Do message) {
    if (message.revision != _console.revision) {
      return const .refused(.staleRevision);
    }
    final command = message.command;
    final within = command is HitPad ? _hitWithin : _commandWithin;
    if (_now() - message.at > within.inMicroseconds) {
      return const .refused(.tooLate);
    }
    if (command is UndoEdit && _undoKeys[command.undo] != message.revision) {
      return const .refused(.notFound);
    }
    return null;
  }

  void _keepUndo(Do message, CommandAnswer answer) {
    if (message.command case UndoEdit(:final undo)
        when answer.status == ResultStatus.ok) {
      _undoKeys.remove(undo);
    }
    if (answer.undo case final undo?) {
      _undoKeys[undo] = message.revision;
      if (_undoKeys.length > _maxUndo) _undoKeys.remove(_undoKeys.keys.first);
    }
  }

  /// Reads the socket only while there is room for another command.
  void _throttle() {
    final messages = _messages;
    if (messages == null) return;
    if (_pending >= _maxPending) {
      if (!messages.isPaused) messages.pause();
    } else if (messages.isPaused) {
      messages.resume();
    }
  }

  // What the device is told.

  void _ring() {
    _hasNews = true;
    if (_bell case final bell? when !bell.isCompleted) bell.complete();
  }

  Future<void> _news() async {
    while (!_hasNews) {
      await (_bell = Completer()).future;
    }
    _hasNews = false;
  }

  Stream<ServerMessage> _outgoing() async* {
    try {
      while (_hello == null && !_ended) {
        await _news();
      }
      if (!_ended) {
        yield _welcome;
        yield _snapshot();
      }
      while (!_ended) {
        for (final message in _round()) {
          if (_ended) break;
          yield message;
        }
        await Future<void>.delayed(_pace);
        await _news();
      }
    } on Object catch (error) {
      _log('companion: the state could not be read: $error');
      return;
    }
    if (_bye case final reason?) {
      yield ServerBye(
        reason,
        protocol: reason == ByeReason.wrongVersion ? _welcome.protocol : null,
      );
    }
  }

  Snapshot _snapshot() {
    _viewChanged = false;
    _sent = _view();
    return Snapshot(revision: _sentRevision = _console.revision, state: _sent);
  }

  Map<String, StateValue> _view() => _console.view(
    boards: {
      if (_watch.board case final board?
          when BoardPlace.tryParse(board) != null)
        board,
    },
    language: _hello!.language,
    shelf: _wantsShelf,
  );

  /// All that is new. Each message is built when it is asked for.
  Iterable<ServerMessage> _round() sync* {
    // Taken before the state is read, so that no result is ahead of its patch.
    final results = _results;
    _results = [];
    if (_viewChanged) {
      if (_patch() case final patch?) yield patch;
    }
    for (final result in results) {
      yield result;
      // Asked for the next one, so the socket took this one.
      _pending--;
      _throttle();
    }
    if (_anchors case final anchors?) {
      _anchors = null;
      yield anchors;
    }
    if (_wavesDue) {
      _wavesDue = false;
      yield* _newWaves();
    }
    if (_levels case final levels?) {
      _levels = null;
      if (levels != _sentLevels) yield Meters(_sentLevels = levels);
    }
  }

  Patch? _patch() {
    _viewChanged = false;
    final view = _view();
    final revision = _console.revision;
    final changes = {
      for (final MapEntry(:key, :value) in view.entries)
        if (_sent[key] != value) key: value,
      for (final key in _sent.keys)
        if (!view.containsKey(key)) key: null,
    };
    if (changes.isEmpty && revision == _sentRevision) return null;
    _sent = view;
    return Patch(revision: _sentRevision = revision, state: changes);
  }

  Iterable<Wave> _newWaves() sync* {
    final channels = _sent.keys.map(StateKeys.channelOf).nonNulls.toSet();
    for (final channel in {..._sentWaves.keys, ...channels}) {
      // A track that is gone has none either, and the device must hear it.
      final wave =
          (channels.contains(channel) ? _console.wave(channel) : null) ??
          Wave(channel: channel, peaks: Uint8List(0));
      if (wave == _sentWaves[channel]) continue;
      yield _sentWaves[channel] = wave;
    }
  }

  static LiveLevels _loudest(LiveLevels a, LiveLevels b) => LiveLevels(
    tracks: [
      for (final (channel, level) in b.tracks.indexed)
        max(a.tracks.elementAtOrNull(channel) ?? 0, level),
    ],
    inputs: {
      for (final MapEntry(key: id, :value) in b.inputs.entries)
        id: max(a.inputs[id] ?? 0, value),
    },
  );
}
