import 'dart:async';
import 'dart:developer';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_store_client/testing.dart';

import 'flaky_network.dart';
import 'stage_console.dart';

/// Waits for real time to bring [done]. It fails when that takes too long.
Future<void> until(bool Function() done, {required String what}) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > const Duration(seconds: 15)) fail('never: $what');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

/// A console and the devices that control it, with everything between them
/// that is real on stage too: both repositories, the server, the client and
/// the sockets.
class BothEnds {
  new _();

  /// Turns a console on and puts it on a network. It ends with the test.
  static Future<BothEnds> start() async {
    final ends = BothEnds._();
    await ends._start();
    addTearDown(ends._close);
    return ends;
  }

  StageConsole console = StageConsole();

  /// The console's end.
  late CompanionRepository repository;
  late final FlakyNetwork network;

  /// What the console logged as broken.
  final List<String> log = [];

  final _MemoryStore _store = _MemoryStore();
  final List<Device> _devices = [];

  /// What the console's end opens its server with.
  final FreePort server = FreePort();

  ConsoleAddress get address => ConsoleAddress('127.0.0.1', network.port);

  Future<void> _start() async {
    repository = await _boot();
    network = await FlakyNetwork.to(server.port!);
  }

  Future<CompanionRepository> _boot() async {
    final repository = CompanionRepository(
      server: server,
      store: _store,
      consoleName: 'Segno',
      log: log.add,
    )..attach(console);
    await repository.setEnabled(enabled: true);
    expect(repository.state.status, CompanionStatus.on);
    return repository;
  }

  /// Turns the console off and on again.
  Future<void> restart(StageConsole next) async {
    await repository.close();
    console = next;
    repository = await _boot();
  }

  /// A device that is not paired.
  Device device(String installId) {
    final device = Device._(this, installId);
    _devices.add(device);
    return device;
  }

  /// A device that is paired and online.
  Future<Device> linked(String installId) async {
    final device = this.device(installId);
    await device.pair();
    await device.online();
    return device;
  }

  /// Waits until [devices] show what the console has, and checks it.
  Future<void> expectSame(Iterable<Device> devices) async {
    for (final device in devices) {
      final started = Stopwatch()..start();
      while (!device._isSame && started.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(device.shown, device._expected);
    }
  }

  Future<void> _close() async {
    for (final device in _devices) {
      await device.app.close();
    }
    await repository.close();
    await network.close();
    expect(log, isEmpty);
  }
}

/// A phone or a tablet with the app.
class Device {
  new _(this._ends, String installId) : tokens = _Tokens(installId) {
    app = newApp();
  }

  final BothEnds _ends;

  /// The app's end. A test that starts it anew gives another one.
  late ConsoleRepository app;
  final FakeTokenStore tokens;
  final FakeDiscoveryClient discovery = FakeDiscoveryClient();
  final FakeDocumentStore documents = FakeDocumentStore();
  final SocketConsoleLinkClient client = SocketConsoleLinkClient();

  /// What the app told the player.
  final List<CommandReason> refusals = [];

  /// The status of each state, without repeats.
  final List<ConsoleLinkStatus> statuses = [];

  /// The board that the app shows.
  String? _board;
  bool _sawShelf = false;

  ConsoleRepository newApp() {
    final app = ConsoleRepository(
      link: client,
      discovery: discovery,
      tokens: tokens,
      documents: documents,
      version: '0.1.0',
      language: () => 'es',
      // No two devices started their clocks together.
      now: () => Timeline.now - const Duration(hours: 3).inMicroseconds,
    );
    app.refusals.listen(refusals.add);
    app.states.listen((state) {
      if (statuses.lastOrNull != state.link) statuses.add(state.link);
    });
    return app;
  }

  /// Pairs with the code that the console shows.
  Future<void> pair() async {
    _ends.repository.openPairing();
    await app.pair(
      _ends.address,
      code: _ends.repository.state.code!,
      deviceName: 'A device',
    );
    _ends.repository.closePairing();
  }

  Future<void> online() => reaches(ConsoleLinkStatus.online);

  Future<void> reaches(ConsoleLinkStatus link) =>
      until(() => app.state.link == link, what: '$link');

  /// The player goes to [page], and on Sounds to [board].
  void show(CompanionPage page, {String? board}) {
    app
      ..showBoard(board)
      ..show(page);
    _board = page == CompanionPage.sounds ? board : null;
    _sawShelf |= page == CompanionPage.sounds;
  }

  double? gainOf(int channel) =>
      app.value<TrackInfo>(StateKeys.track(channel))?.gain;

  Map<String, StateValue> get _expected =>
      _ends.console.view(boards: {?_board}, language: 'es', shelf: _sawShelf);

  /// Everything the app has, of all that a console can have.
  Map<String, StateValue> get shown => {
    for (final key in {..._ends.console.state.keys, ..._everyKey})
      key: ?app.value<StateValue>(key),
  };

  static final Set<String> _everyKey = {
    ...StageConsole.songOf('', tracks: 8).keys,
    for (var id = 0; id < 40; id++) StateKeys.input(id),
  };

  bool get _isSame => equals(_expected).matches(shown, {});
}

class _Tokens extends FakeTokenStore {
  new(this._installId);

  final String _installId;

  @override
  Future<String> installId() async => _installId;
}

class _MemoryStore implements CompanionDeviceStore {
  CompanionSettings _settings = const CompanionSettings();

  @override
  Future<CompanionSettings> load() async => _settings;

  @override
  Future<void> save(CompanionSettings settings) async => _settings = settings;
}

/// The console's server on a port that is free, and on the same one again when
/// it comes back.
class FreePort implements CompanionServerClient {
  int? port;

  /// The version it says it speaks.
  int protocol = kCompanionProtocolVersion;

  @override
  Future<CompanionServer> bind({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
  }) async {
    final server = await const HttpCompanionServerClient().bind(
      port: this.port ?? 0,
      certificate: certificate,
      privateKey: privateKey,
      requests: _Requests(requests, this),
    );
    this.port = server.port;
    return server;
  }
}

/// The console's own answers, with the version of [_server].
class _Requests implements CompanionRequests {
  const new(this._console, this._server);

  final CompanionRequests _console;
  final FreePort _server;

  @override
  HelloReply hello() {
    final HelloReply(:consoleName, :pairing) = _console.hello();
    return HelloReply(
      consoleName: consoleName,
      pairing: pairing,
      protocol: _server.protocol,
    );
  }

  @override
  PairStartReply startPairing(PairStartAsk ask, {required String address}) =>
      _console.startPairing(ask, address: address);

  @override
  Future<PairFinishReply> finishPairing(PairFinishAsk ask) =>
      _console.finishPairing(ask);

  @override
  Future<String?> deviceOf(String token) => _console.deviceOf(token);

  @override
  bool mayConnect(String deviceId) => _console.mayConnect(deviceId);

  @override
  void connected(CompanionConnection connection) =>
      _console.connected(connection);

  @override
  Future<ServedTake?> files(String takeId) => _console.files(takeId);

  @override
  Future<PeaksReply> peaks(String takeId) => _console.peaks(takeId);

  @override
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  }) => _console.takePedals(takeId, language: language);

  @override
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  }) => _console.setTakePedals(takeId, track, ask, language: language);

  @override
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  }) => _console.remade(takeId, track, name, deviceId: deviceId);

  @override
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  }) => _console.remadePiece(takeId, track, name, piece, deviceId: deviceId);

  @override
  Stream<bool> get downloadsPaused => _console.downloadsPaused;
}
