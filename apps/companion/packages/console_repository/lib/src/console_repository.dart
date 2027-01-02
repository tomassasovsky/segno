import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/src/another_console.dart';
import 'package:console_repository/src/console_clock.dart';
import 'package:console_repository/src/console_commands.dart';
import 'package:console_repository/src/console_mirror.dart';
import 'package:console_repository/src/console_state.dart';
import 'package:console_repository/src/control_hold.dart';
import 'package:console_repository/src/known_consoles.dart';
import 'package:console_repository/src/link_clock.dart';
import 'package:discovery_client/discovery_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:token_store_client/token_store_client.dart';

/// Finds the console, pairs with it, keeps the link and mirrors its state.
///
/// Its values are the console's own: a command changes nothing here, what the
/// console says after it does. Only a control under a finger has the finger's
/// value: [hold].
class ConsoleRepository {
  /// Creates a [ConsoleRepository]. It tells the console the [_version] of this
  /// app, and at each new link the [_language] of the texts it wants: `en` or
  /// `es`. Its time is [now], in µs, which never goes back.
  new({
    required ConsoleLinkClient link,
    required this._discovery,
    required this._tokens,
    required DocumentStore documents,
    required this._version,
    required this._language,
    int Function()? now,
  }) : _client = link,
       _known = KnownConsoles(documents: documents, tokens: _tokens),
       _clock = LinkClock(now ?? _timelineNow);

  static int _timelineNow() => Timeline.now;

  /// The console answers a question each second. After this long without a
  /// word it is [ConsoleLinkStatus.quiet].
  static const Duration _quietAfter = Duration(milliseconds: 2500);

  /// How long it may stay quiet before the link is given up.
  static const Duration _giveUpAfter = Duration(milliseconds: 3500);

  static const Duration _lostAfter = Duration(seconds: 5);

  static const List<Duration> _retryAfter = [
    Duration(milliseconds: 250),
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];
  static const Duration _retryFullAfter = Duration(seconds: 10);

  /// How often it is tried again after something that is not the protocol.
  static const int _maxBadLinks = 5;

  /// How often the token is read again before the player is asked to pair.
  static const int _maxUnread = 5;

  /// A link this long, in µs, was a good one, however it ended.
  static const int _goodLink = 10000000;

  final ConsoleLinkClient _client;
  final DiscoveryClient _discovery;
  final TokenStore _tokens;
  final String _version;
  final String Function() _language;
  final KnownConsoles _known;
  final LinkClock _clock;
  final ConsoleMirror _mirror = ConsoleMirror();
  late final ConsoleCommands _commands = ConsoleCommands(
    mirror: _mirror,
    clock: _clock,
    listens: () => _link != null && _state.link == ConsoleLinkStatus.online,
    say: (message) => _link?.link.send(message),
  );

  final StreamController<ConsoleState> _states = StreamController.broadcast();
  final StreamController<LiveLevels> _levels = StreamController.broadcast();

  ConsoleState _state = const ConsoleState();
  ConsoleAccess? _access;
  CompanionPage _page = CompanionPage.none;
  String? _board;
  Watch _watch = const Watch(CompanionPage.none);

  /// The console to stay linked with. Null when none is chosen, and when the
  /// player has to do something first.
  _Target? _target;
  _OpenLink? _link;

  /// Counts the tries, so that an older one that still waits knows it is over.
  int _try = 0;
  int _failures = 0;
  int _badLinks = 0;

  /// How often in a row the token could not be read.
  int _unread = 0;
  String? _spareInstallId;
  Timer? _retry;
  Timer? _silence;
  Timer? _lost;

  StreamSubscription<List<FoundConsole>>? _looking;
  Set<ConsoleAddress> _sightings = const {};

  /// The sightings that were other consoles.
  final Set<ConsoleAddress> _others = {};

  /// How the link is now.
  ConsoleState get state => _state;

  /// Each new [state].
  Stream<ConsoleState> get states => _states.stream;

  /// The consoles on the network, and again at each change. It looks only while
  /// somebody listens.
  Stream<List<FoundConsole>> get found => _discovery.find();

  /// What opens the paired console, for its files. Null when none is paired.
  ConsoleAccess? get access => _access;

  /// The console's value for [key], one of [StateKeys]. Null when it has none,
  /// and before the first link. While the link is down it is the last one.
  T? value<T extends StateValue>(String key) => _mirror.value(key);

  /// The value for [key] now, and again at each change.
  Stream<T?> watchValue<T extends StateValue>(String key) => _mirror.watch(key);

  /// The ids of the console's inputs in order, now and again when one comes or
  /// goes. Each has an [InputInfo].
  Stream<List<int>> get inputs => _mirror.watchInputs;

  /// How loud the tracks and the inputs are, while a page shows it.
  Stream<LiveLevels> get levels => _levels.stream;

  /// Where the loops are, and their pictures.
  ConsoleClock get clock => _clock;

  /// Asks the console to do [command]. It never fails: with no link, or a quiet
  /// one, the answer is at once that it was not done. Nothing is sent later.
  ///
  /// An answer with a key to take the change back makes it one step to [undo].
  Future<CommandAnswer> send(Command command) => _commands.send(command);

  /// Like [send], for a tap that changes a value: one step to [undo], for which
  /// [back] puts the old value back.
  Future<CommandAnswer> edit(Command command, {required Command back}) =>
      _commands.send(command, back: back);

  /// Mutes the track at [channel], or brings it in, when the player can.
  Future<void> switchTrackMute(int channel) async {
    final track = value<TrackInfo>(StateKeys.track(channel));
    if (track == null || !track.canMute) return;
    final muted = track.isMutedByPlayer;
    final to = SetTrackMute(channel: channel, muted: !muted);
    await (track.parked
        // Its mute was the one of Stop, which no command brings back, so it is
        // no step to undo.
        ? send(to)
        : edit(
            to,
            back: SetTrackMute(channel: channel, muted: muted),
          ));
  }

  /// A finger touches a control: one step to [undo], for which [back] puts the
  /// old value back. It [isTaps] when the finger is up between its turns, as
  /// for steps of the tempo: [undo] then ends it, and takes it back.
  ControlHold hold({required Command back, bool isTaps = false}) =>
      _commands.hold(back: back, isTaps: isTaps);

  /// Why the console did not do what the player asked, once for each gesture,
  /// by whichever page: what one place in the app tells the player. It is
  /// [CommandReason.failed] too when nothing was sent, and [state] says that
  /// the link is why.
  ///
  /// Not in it are [CommandReason.replaced], and the answer to an [OpenSession]
  /// that it [CommandReason.wouldInterrupt]: that is a question to the player.
  Stream<CommandReason> get refusals => _commands.refusals;

  /// How many steps [undo] has now, and again at each change.
  Stream<int> get undoDepth => _commands.undoDepth;

  /// Takes the last change of this device back. A value that someone else
  /// changed since is theirs: the step before it is taken back instead.
  Future<void> undo() => _commands.undo();

  /// Tells the console which [page] the player looks at. It sends more of that.
  void show(CompanionPage page) {
    _page = page;
    _lookAt();
  }

  /// Chooses the [board], a [BoardPlace.text], whose pedals the console sends
  /// while [CompanionPage.sounds] shows. It stays chosen while another page
  /// does.
  void showBoard(String? board) {
    _board = board;
    _lookAt();
  }

  void _lookAt() {
    final watch = Watch(
      _page,
      board: _page == CompanionPage.sounds ? _board : null,
    );
    if (watch == _watch) return;
    _watch = watch;
    if (_link case _OpenLink(boot: String(), :final link)) link.send(watch);
  }

  /// Asks who is at [address], and whether it shows a code now. It changes
  /// nothing here. A console whose id is in [ConsoleState.known] needs no code.
  ///
  /// Throws: a [LinkException] when no console answers there.
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address) =>
      _client.hello(address);

  /// Finds the console that shows [link], at whichever of its addresses answers
  /// first: this device may be on only one of its networks.
  ///
  /// Throws: a [NoConsole] when nobody answers, an [AnotherConsole] when only
  /// others do.
  Future<({ConsoleAddress address, HelloReply reply})> find(
    PairingLink link,
  ) async {
    final found = Completer<({ConsoleAddress address, HelloReply reply})?>();
    var isAnother = false;

    Future<void> ask(ConsoleAddress address) async {
      try {
        final (:consoleId, :reply) = await _client.hello(address);
        if (consoleId != link.consoleId) {
          isAnother = true;
        } else if (!found.isCompleted) {
          found.complete((address: address, reply: reply));
        }
      } on LinkException {
        // Not there.
      }
    }

    unawaited(
      Future.wait([
        for (final (:host, :port) in link.addresses)
          ask(ConsoleAddress(host, port)),
      ]).then((_) {
        if (!found.isCompleted) found.complete(null);
      }),
    );
    return await found.future ??
        (throw isAnother ? const AnotherConsole() : const NoConsole());
  }

  /// Reads the consoles this device knows, and links with the one it used last.
  /// The app calls it once, at its start.
  Future<void> load() async {
    await _known.load();
    if (_states.isClosed || _target != null) return;
    if (_known.list.firstOrNull case final last?) {
      _choose(_Target(last.address, id: last.id), console: last);
    }
  }

  /// Links with the console at [address] and stays with it from now on. It
  /// never fails: [state] says how it goes, with [ConsoleRefusal.forgotten]
  /// when this device is not paired with it. [ConsoleAddress.pretend] needs no
  /// pairing.
  Future<void> connect(ConsoleAddress address) async {
    await _known.load();
    if (_states.isClosed) return;
    final console = _known.list
        .where((console) => console.address == address)
        .firstOrNull;
    _choose(
      _Target(address, id: console?.id, takesKnown: true),
      console: console,
    );
  }

  /// Pairs with the console at [address], which shows [code], and links with
  /// it, unless another one was chosen meanwhile. The console lists this device
  /// as [deviceName], of which it takes [kMaxDeviceNameLength] characters.
  ///
  /// Throws: a [LinkException] when the console refuses or is not there, a
  /// [TokenStoreException] when this device can keep no id for itself. One that
  /// can no longer read its pairing gets an id until the app ends, or it could
  /// never pair again.
  Future<void> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
  }) async {
    final before = _target;
    final (
      :consoleId,
      reply: PairAccepted(:consoleName, :token),
    ) = await _client.pair(
      address,
      code: code,
      deviceName: _shortened(deviceName),
      installId: await _installId(),
    );
    await _known.keepToken(consoleId, token);
    await _known.load();
    if (_states.isClosed) return;
    final console = KnownConsole(
      id: consoleId,
      name: consoleName,
      address: address,
    );
    final chosen = _target;
    if (chosen != null && chosen != before && chosen.address != address) {
      _known.add(console);
      return _stay();
    }
    _known.use(console);
    _choose(_Target(address, id: consoleId), console: console);
  }

  /// Ends the pairing with [consoleId] on this device.
  Future<void> forget(String consoleId) async {
    await _known.load();
    if (_states.isClosed) return;
    final removed = _known.remove(consoleId);
    if (_state.console?.id == consoleId) {
      _target = null;
      _access = null;
      unawaited(_disconnect());
      _forgetValues();
      _become(ConsoleLinkStatus.none, about: null);
    } else {
      _stay();
    }
    await removed;
  }

  /// The app is on the screen again: the link and the clock may be old.
  Future<void> resumed() async {
    if (_link != null) {
      _clock.resumed();
    } else if (_target != null) {
      _failures = 0;
      unawaited(_connect());
    }
  }

  /// Ends the link for good. The app never does. A test has to, or the link's
  /// timers are still there when it ends.
  Future<void> close() async {
    _target = null;
    final ended = _disconnect();
    _commands.close();
    _mirror.close();
    _clock.close();
    unawaited(_states.close());
    unawaited(_levels.close());
    await ended;
  }

  /// As much of [name] as a console takes, without half a character at its end.
  static String _shortened(String name) {
    final short = StringBuffer();
    for (final rune in name.runes) {
      final character = String.fromCharCode(rune);
      if (short.length + character.length > kMaxDeviceNameLength) break;
      short.write(character);
    }
    return '$short';
  }

  // How the link is.

  void _become(
    ConsoleLinkStatus link, {
    required KnownConsole? about,
    ConsoleRefusal? refusal,
  }) {
    final next = ConsoleState(
      link: link,
      refusal: refusal,
      console: about,
      known: _known.list,
    );
    if (next == _state) return;
    _state = next;
    _states.add(next);
  }

  /// The same as before, for a new list of consoles.
  void _stay({KnownConsole? about}) => _become(
    _state.link,
    refusal: _state.refusal,
    about: about ?? _state.console,
  );

  void _forgetValues() {
    _mirror.replace(const {});
    _clock.clear();
  }

  /// The player has to do something before this console is tried again.
  void _stop(ConsoleRefusal refusal) {
    _target = null;
    unawaited(_disconnect());
    _become(ConsoleLinkStatus.refused, refusal: refusal, about: _state.console);
  }

  void _stopForgotten() {
    // It would seem to need no code otherwise.
    if (_state.console case final console?) {
      unawaited(_known.remove(console.id));
    }
    _access = null;
    _stop(ConsoleRefusal.forgotten);
  }

  void _stopOtherVersion(int? protocol) => _stop(
    (protocol ?? 0) > kCompanionProtocolVersion
        ? ConsoleRefusal.appTooOld
        : ConsoleRefusal.consoleTooOld,
  );

  Future<String> _installId() async {
    if (_spareInstallId case final id?) return id;
    try {
      return await _tokens.installId();
    } on TokenStoreException {
      if (_unread <= _maxUnread) rethrow;
      final random = Random.secure();
      return _spareInstallId = base64Url.encode([
        for (var i = 0; i < 18; i++) random.nextInt(256),
      ]);
    }
  }

  // Trying.

  void _choose(_Target target, {required KnownConsole? console}) {
    unawaited(_disconnect());
    if (console == null || console.id != _state.console?.id) {
      _access = null;
      _forgetValues();
    }
    _target = target;
    _failures = 0;
    _badLinks = 0;
    _unread = 0;
    _become(ConsoleLinkStatus.connecting, about: console);
    unawaited(_connect());
  }

  Future<void> _connect() async {
    final target = _target;
    if (target == null || _link != null) return;
    _retry?.cancel();
    final current = ++_try;
    try {
      final met = await _meet(target, isOver: () => current != _try);
      if (met == null || current != _try) return;
      final (:consoleId, :reply) = met;
      if (reply.protocol != kCompanionProtocolVersion) {
        return _stopOtherVersion(reply.protocol);
      }
      // Asked for anew each time: it is not kept anywhere else.
      final token = target.isPretend ? '' : await _known.token(consoleId);
      if (current != _try) return;
      _unread = 0;
      if (token == null) return _stopForgotten();
      final access = ConsoleAccess(
        address: target.address,
        consoleId: consoleId,
        token: token,
      );
      _access = access;
      final link = await _client.open(
        access,
        hello: ClientHello(app: _version, language: _language()),
      );
      if (current != _try) return unawaited(link.close());
      _opened(link);
    } on TokenStoreException {
      if (current != _try) return;
      _unread++;
      if (_unread <= _maxUnread) return _tryAgain();
      // It may never be read again, so the player can pair anew. Until then
      // the pairing is kept: it may still be good.
      _become(
        ConsoleLinkStatus.refused,
        refusal: ConsoleRefusal.unreadable,
        about: _state.console,
      );
      _tryAgain(after: _retryFullAfter);
    } on LinkException catch (exception) {
      if (current != _try) return;
      switch (exception) {
        case UnknownDevice():
          _stopForgotten();
        case TooManyDevices():
          _become(
            ConsoleLinkStatus.refused,
            refusal: ConsoleRefusal.tooManyDevices,
            about: _state.console,
          );
          _tryAgain(after: _retryFullAfter);
        case BadReply():
          _tryAgainAfterBadLink();
        case _:
          _notThere(target);
      }
    }
  }

  /// Finds [target], where it was or where a console was seen, and asks it who
  /// it is. Its token goes to no other console, and an address can become
  /// another one's. Null when [isOver] while it asked.
  ///
  /// Throws: a [NoConsole] when it is nowhere.
  Future<FromConsole<HelloReply>?> _meet(
    _Target target, {
    required bool Function() isOver,
  }) async {
    for (final address in {..._sightings.difference(_others), target.address}) {
      final FromConsole<HelloReply> met;
      try {
        met = await _client.hello(address);
      } on LinkException {
        if (isOver()) return null;
        continue;
      }
      if (isOver()) return null;
      final (consoleId: id, :reply) = met;
      final isMeant =
          target.id == null ||
          target.id == id ||
          (target.takesKnown && _known.withId(id) != null);
      if (!isMeant) {
        _others.add(address);
        continue;
      }
      target
        ..id = id
        ..address = address
        ..takesKnown = false;
      if (_state.console case final console? when console.id != id) {
        _forgetValues();
      }
      _stay(
        about: KnownConsole(id: id, name: reply.consoleName, address: address),
      );
      return met;
    }
    throw const NoConsole();
  }

  void _notThere(_Target target) {
    if (_state.refusal != ConsoleRefusal.turnedOff) {
      if (!target.wasOnline) {
        _become(ConsoleLinkStatus.searching, about: _state.console);
      } else if (_state.link == ConsoleLinkStatus.refused) {
        _become(ConsoleLinkStatus.lost, about: _state.console);
      }
    }
    _look(target);
    _tryAgain();
  }

  void _tryAgain({Duration? after}) {
    final pause =
        after ?? _retryAfter[_failures.clamp(0, _retryAfter.length - 1)];
    _failures++;
    _retry?.cancel();
    _retry = Timer(pause, () => unawaited(_connect()));
  }

  void _tryAgainAfterBadLink() {
    if (_badLinks == _maxBadLinks) return _stop(ConsoleRefusal.misunderstood);
    _badLinks++;
    _tryAgain(after: _retryAfter.last);
  }

  /// Watches where consoles are seen. A sighting has no id, so each is asked.
  void _look(_Target target) {
    if (_looking != null || target.id == null || target.isPretend) return;
    _looking = _discovery.find().listen((consoles) {
      final sightings = {
        for (final FoundConsole(:host, :port) in consoles)
          ConsoleAddress(host, port),
      };
      final isNew = sightings.difference(_sightings).isNotEmpty;
      _sightings = sightings;
      _others.retainAll(sightings);
      if (isNew) unawaited(_connect());
    });
  }

  void _lookNoMore() {
    unawaited(_looking?.cancel());
    _looking = null;
    _sightings = const {};
    _others.clear();
  }

  // An open link.

  void _opened(ConsoleLink link) {
    _lookNoMore();
    final open = _OpenLink(link, since: _clock.now);
    _link = open;
    open.listen(_hear);
    unawaited(
      link.done.then((end) {
        if (_link == open) _ended(end);
      }),
    );
    _waitForWord();
  }

  /// Ends the link and every try.
  Future<void> _disconnect() async {
    _try++;
    _retry?.cancel();
    _lost?.cancel();
    _lookNoMore();
    await _hangUp();
  }

  Future<void> _hangUp() async {
    final open = _link;
    if (open == null) return;
    _link = null;
    _silence?.cancel();
    _clock.stop();
    _commands.unlinked();
    await open.close();
  }

  void _ended(LinkEnd end) {
    final open = _link!;
    if (_clock.now - open.since >= _goodLink) _badLinks = 0;
    final wasOnline =
        _state.link == ConsoleLinkStatus.online ||
        _state.link == ConsoleLinkStatus.quiet;
    if (wasOnline) {
      // Before the commands hear of it: from now on nothing is sent.
      _become(ConsoleLinkStatus.connecting, about: _state.console);
      _lost = Timer(_lostAfter, () {
        if (_state.link == ConsoleLinkStatus.connecting) {
          _become(ConsoleLinkStatus.lost, about: _state.console);
        }
      });
    }
    unawaited(_hangUp());
    switch (end.reason) {
      case ByeReason.forgotten:
        _stopForgotten();
      case ByeReason.wrongVersion:
        _stopOtherVersion(end.protocol);
      case ByeReason.replaced:
        _stop(ConsoleRefusal.replaced);
      case ByeReason.badMessage:
        _tryAgainAfterBadLink();
      case ByeReason.turnedOff:
        _become(
          ConsoleLinkStatus.refused,
          refusal: ConsoleRefusal.turnedOff,
          about: _state.console,
        );
        _tryAgain();
      case ByeReason.shuttingDown || ByeReason.closing || null:
        if (wasOnline) {
          _tryAgain();
        } else {
          _notThere(_target!);
        }
    }
  }

  void _waitForWord() {
    _silence?.cancel();
    _silence = Timer(_quietAfter, () {
      if (_state.link == ConsoleLinkStatus.online) {
        _become(ConsoleLinkStatus.quiet, about: _state.console);
      }
      _silence = Timer(_giveUpAfter, () => _ended(const LinkEnd()));
    });
  }

  void _hear(ServerMessage message) {
    final at = _clock.now;
    final open = _link!;
    _waitForWord();
    switch (message) {
      case Welcome():
        _welcomed(message, open);
      case Snapshot(:final revision, :final state):
        final boot = open.boot;
        if (boot == null) return _misunderstood();
        final epoch = (boot: boot, revision: revision);
        // The console sends what it has now, not what is gone.
        if (_clock.epoch != epoch) _clock.clear();
        _mirror
          ..revision = revision
          ..replace(state);
        _clock.turn(epoch);
        open.isReady = true;
      case Patch(:final revision, :final state):
        final boot = open.boot;
        if (boot == null || !open.isReady) return _misunderstood();
        if (revision != _mirror.revision) _commands.startOver();
        _mirror
          ..revision = revision
          ..patch(state);
        _clock.turn((boot: boot, revision: revision));
      case Result():
        _commands.answered(message);
      case Meters(:final levels):
        _levels.add(levels);
      case Anchors():
        _clock.anchored(message);
      case Wave():
        _clock.pictured(message);
      case ClockReply():
        _clock.answered(message, at: at);
      case ServerBye():
        // The end of the link says the same.
        break;
    }
    if (open.isReady && _clock.known) _online();
  }

  void _welcomed(Welcome welcome, _OpenLink open) {
    open.boot = welcome.boot;
    _commands.linked();
    final target = _target!;
    final console = KnownConsole(
      id: target.id!,
      name: welcome.consoleName,
      address: target.address,
    );
    if (!target.isPretend) _known.use(console);
    _stay(about: console);
    if (_watch.page != CompanionPage.none) open.link.send(_watch);
    _clock.start(open.link.send);
  }

  /// The console broke the order of the messages.
  void _misunderstood() => _ended(const LinkEnd(reason: ByeReason.badMessage));

  void _online() {
    if (_state.link == ConsoleLinkStatus.online) return;
    _lost?.cancel();
    _failures = 0;
    _target?.wasOnline = true;
    _become(ConsoleLinkStatus.online, about: _state.console);
  }
}

/// The console to stay linked with.
class _Target {
  new(this.address, {this.id, this.takesKnown = false});

  /// Where it answered last.
  ConsoleAddress address;

  /// Its id, or null until it answered.
  String? id;

  /// Whether another console that this device knows is as good, when that one
  /// answers now: the player chose the address, and not the console.
  bool takesKnown;

  /// Whether there was a link with it since it was chosen.
  bool wasOnline = false;

  bool get isPretend => address == ConsoleAddress.pretend;
}

/// A link that is open.
class _OpenLink {
  new(this.link, {required this.since});

  final ConsoleLink link;

  /// When it opened.
  final int since;

  /// Which start of the console it is, once the console said it.
  String? boot;

  /// Whether the whole state came.
  bool isReady = false;

  StreamSubscription<ServerMessage>? _messages;

  void listen(void Function(ServerMessage message) hear) =>
      _messages = link.messages.listen(hear);

  /// Hears nothing more from now on, and hangs up.
  Future<void> close() async {
    unawaited(_messages?.cancel());
    await link.close();
  }
}
