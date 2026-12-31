import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_link_client.dart';
import 'package:console_link_client/src/pretend_console.dart';

/// How long the pretend console waits between two patches, and between two
/// levels.
const Duration _frame = Duration(milliseconds: 33);

/// How often it says where the loops are.
const Duration _anchorsEvery = Duration(seconds: 2);

/// How long it takes to load a session.
const Duration _loadTime = Duration(milliseconds: 300);

/// The picture of a track without a loop.
final Uint8List _noPicture = Uint8List(0);

/// How old a command may be, in µs: a hit on a pad, and any other one.
const int _hitLimit = 250000;
const int _limit = 1000000;

/// The [ConsoleLink] to a [PretendConsole]. It says things in the order the
/// real one does: the welcome, the whole state, then what changed, and the
/// result of a command after the state it made.
class PretendConsoleLink implements ConsoleLink {
  /// Creates a [PretendConsoleLink]. Its settings are asked for each time: how
  /// long a message is on its way, the console's time in µs, and what the
  /// console answers instead of doing a command, if anything.
  new(
    this._console, {
    required this._delay,
    required this._now,
    required this._answer,
    required this._boot,
  });

  final PretendConsole _console;
  final Duration Function() _delay;
  final int Function() _now;
  final CommandAnswer? Function() _answer;
  final String _boot;

  final StreamController<ServerMessage> _messages = StreamController(
    sync: true,
  );
  final Completer<LinkEnd> _done = Completer();

  // On their way, or held back by the silence.
  final Set<Timer> _flying = {};
  final Queue<void Function()> _held = Queue();
  bool _silent = false;

  // What the app looks at.
  String _language = 'en';
  CompanionPage _page = CompanionPage.none;
  String? _board;
  bool _shelf = false;

  // What the app knows.
  Map<String, StateValue> _known = const {};
  int? _knownRevision;
  LiveLevels? _knownLevels;
  final Map<int, Uint8List> _knownPictures = {};

  final List<Result> _results = [];
  Timer? _patching;
  Timer? _levelling;
  Timer? _anchoring;
  Timer? _loading;

  @override
  Stream<ServerMessage> get messages => _messages.stream;

  @override
  Future<LinkEnd> get done => _done.future;

  /// Whether it ended.
  bool get ended => _done.isCompleted;

  /// Lets nothing through, either way, while it is [silent]. What was said
  /// meanwhile comes when that is over, as on a network that stood still.
  void hold({required bool silent}) {
    _silent = silent;
    if (silent) return;
    while (_held.isNotEmpty) {
      _held.removeFirst()();
    }
    changed();
  }

  /// The console ends the link as [how] says.
  void end(LinkEnd how) {
    if (how.reason case final reason? when !ended) {
      _messages.add(ServerBye(reason, protocol: how.protocol));
    }
    _end(how);
  }

  @override
  Future<void> close() async => _end(const LinkEnd(reason: .closing));

  void _end(LinkEnd how) {
    if (ended) return;
    for (final timer in [
      ..._flying,
      ?_patching,
      ?_levelling,
      ?_anchoring,
      ?_loading,
    ]) {
      timer.cancel();
    }
    _console.finishLoading();
    _held.clear();
    _done.complete(how);
    unawaited(_messages.close());
  }

  // On the way.

  /// Lets [arrive] happen after the delay, and not while it is silent. What
  /// was sent first arrives first.
  void _carry(void Function() arrive) {
    void land() {
      if (ended) return;
      if (_silent) {
        _held.add(arrive);
      } else {
        arrive();
      }
    }

    final delay = _delay();
    if (delay == Duration.zero) {
      scheduleMicrotask(land);
      return;
    }
    late final Timer timer;
    timer = Timer(delay, () {
      _flying.remove(timer);
      land();
    });
    _flying.add(timer);
  }

  void _say(ServerMessage message) => _carry(() => _messages.add(message));

  @override
  void send(ClientMessage message) {
    if (!ended) _carry(() => _hear(message));
  }

  // On the console.

  void _hear(ClientMessage message) {
    switch (message) {
      case ClientHello(:final language):
        _language = language;
        _greet();
      case Watch(:final page, :final board):
        _page = page;
        _board = board;
        _shelf = _shelf || page == .sounds || page == .takes;
        _levelling?.cancel();
        _levelling = page == .mix || page == .sounds
            ? Timer.periodic(_frame, (_) => _sayLevels())
            : null;
        changed();
      case final Do command:
        _results.add(Result(id: command.id, answer: _do(command)));
        changed();
      case ClockAsk(:final t1):
        final now = _now();
        _say(ClockReply(t1: t1, t2: now, t3: now));
      case ClientBye():
        _end(const LinkEnd(reason: .closing));
    }
  }

  void _greet() {
    _say(
      Welcome(
        consoleId: kPretendConsoleId,
        consoleName: kPretendConsoleName,
        boot: _boot,
      ),
    );
    _known = _state;
    _knownRevision = _console.revision;
    _say(Snapshot(revision: _console.revision, state: _known));
    _sayAnchors();
    _anchoring = Timer.periodic(_anchorsEvery, (_) {
      if (_console.playing) _sayAnchors();
    });
  }

  Map<String, StateValue> get _state =>
      _console.state(language: _language, shelf: _shelf, board: _board);

  CommandAnswer _do(Do command) {
    final now = _now();
    final limit = command.command is HitPad ? _hitLimit : _limit;
    if (_answer() case final answer?) return answer;
    if (command.revision != _console.revision) {
      return const .refused(.staleRevision);
    }
    if (now - command.at > limit) return const .refused(.tooLate);
    return _console.run(command.command, now: now);
  }

  /// Something may have changed on the console: says what did, at once or when
  /// the last patch is long enough ago.
  void changed() {
    if (_knownRevision == null || ended) return;
    if (_console.loading) {
      _loading ??= Timer(_loadTime, () {
        _loading = null;
        _console.finishLoading();
        changed();
      });
    }
    if (_silent || _patching != null) return;
    if (!_patch()) return;
    _patching = Timer(_frame, () {
      _patching = null;
      changed();
    });
  }

  /// Says what the app does not know yet, and whether there was something.
  bool _patch() {
    final state = _state;
    final patch = {
      for (final MapEntry(:key, :value) in state.entries)
        if (_known[key] != value) key: value,
      for (final key in _known.keys)
        if (!state.containsKey(key)) key: null,
    };
    final moved =
        _knownRevision != _console.revision ||
        patch.containsKey(StateKeys.transport);
    final results = [..._results];
    _known = state;
    _knownRevision = _console.revision;
    _results.clear();
    if (patch.isNotEmpty) {
      _say(Patch(revision: _console.revision, state: patch));
    }
    if (moved) _sayAnchors();
    if (_page == .mix) _sayPictures();
    results.forEach(_say);
    return patch.isNotEmpty || results.isNotEmpty;
  }

  void _sayAnchors() => _say(_console.anchors(_now()));

  void _sayPictures() {
    final pictures = {
      // An empty one takes away that of a loop that is gone.
      for (final channel in _knownPictures.keys) channel: _noPicture,
      ..._console.pictures,
    };
    for (final MapEntry(key: channel, value: peaks) in pictures.entries) {
      if (identical(_knownPictures[channel], peaks)) continue;
      _knownPictures[channel] = peaks;
      _say(Wave(channel: channel, peaks: peaks));
    }
  }

  void _sayLevels() {
    if (_silent) return;
    final levels = _console.levels(_now());
    if (levels == _knownLevels) return;
    _knownLevels = levels;
    _say(Meters(levels));
  }
}

/// `HelloReply.consoleId` of the pretend console.
const String kPretendConsoleId = 'pretend';

/// Its name.
const String kPretendConsoleName = 'Segno';
