import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:pairing_crypto/pairing_crypto.dart';
import 'package:test/test.dart';

/// Runs [body] in fake time, and fails when the repository leaves a timer.
void inFakeTime(void Function(Rig rig) body) => fakeAsync((async) {
  final rig = Rig(async);
  body(rig);
  unawaited(rig.repository.close());
  async.elapse(const Duration(seconds: 3));
  expect(async.pendingTimers, isEmpty);
});

/// The app's side of a pairing that has begun.
typedef PairingApp = ({String exchangeId, PairingProofs proofs});

/// A repository with its server, its store and a console, all scripted.
class Rig {
  new(this.async);

  final FakeAsync async;
  final FakeServerClient server = FakeServerClient();
  final FakeDeviceStore store = FakeDeviceStore();
  final ScriptedConsole console = ScriptedConsole();
  final List<String> log = [];

  late final CompanionRepository repository = CompanionRepository(
    server: server,
    store: store,
    consoleName: 'Segno',
    random: Random(7),
    now: () => now,
    log: log.add,
  );

  int get now => async.elapsed.inMicroseconds;

  CompanionState get state => repository.state;

  CompanionRequests get requests => server.requests!;

  /// Lets everything happen that needs no time.
  void settle() => async.flushMicrotasks();

  void wait(int milliseconds) =>
      async.elapse(Duration(milliseconds: milliseconds));

  /// Turns the server on.
  void start() {
    unawaited(repository.load());
    repository.attach(console);
    unawaited(repository.setEnabled(enabled: true));
    settle();
    expect(state.status, CompanionStatus.on);
  }

  /// Pairs with the code on the console unless there is another one. Gives a
  /// [PairAccepted], or a [PairRefused].
  WireValue pair({
    String installId = 'tablet',
    String? code,
    String address = '10.0.0.2',
  }) => switch (begin(code: code, address: address)) {
    final PairingApp app => finish(app, installId: installId),
    final Object refusal => refusal as PairRefused,
  };

  /// Begins to pair. Gives the app's side as a [PairingApp], or a
  /// [PairRefused].
  Object begin({
    String? code,
    String address = '10.0.0.2',
    List<int>? certificateDer,
  }) {
    final exchange = PairingExchange(
      .app,
      code: code ?? state.code ?? '',
      certificateDer: certificateDer ?? store.saved.certificate!.der,
    );
    return switch (requests.startPairing(
      PairStartAsk(exchange.message),
      address: address,
    )) {
      PairStarted(:final exchangeId, :final message) => (
        exchangeId: exchangeId,
        proofs: exchange.finish(message),
      ),
      final PairRefused refused => refused,
    };
  }

  /// Ends what [begin] began, with the [proof] of [app] unless there is another
  /// one. The console has to show its own proof.
  WireValue finish(
    PairingApp app, {
    String installId = 'tablet',
    Uint8List? proof,
  }) {
    late PairFinishReply reply;
    unawaited(
      requests
          .finishPairing(
            PairFinishAsk(
              exchangeId: app.exchangeId,
              proof: proof ?? app.proofs.mine,
              deviceName: "Ana's $installId",
              installId: installId,
            ),
          )
          .then((value) => reply = value),
    );
    settle();
    switch (reply) {
      case PairFinished(:final proof, :final accepted):
        expect(app.proofs.isTheirs(proof), isTrue);
        return accepted;
      case final PairRefused refused:
        return refused;
    }
  }

  /// The device a [token] opens, as the server asks.
  String? deviceOf(String token) {
    String? id;
    unawaited(requests.deviceOf(token).then((value) => id = value));
    settle();
    return id;
  }

  /// Pairs [installId] and returns the id of its device.
  String paired([String installId = 'tablet']) {
    repository.openPairing();
    wait(1000);
    final reply = pair(installId: installId) as PairAccepted;
    repository.closePairing();
    return reply.deviceId;
  }

  /// Opens a link of [deviceId] and leaves it at that.
  FakeConnection connect(String deviceId) {
    final connection = FakeConnection(deviceId);
    requests.connected(connection);
    settle();
    return connection;
  }

  /// Opens a link of [deviceId], or of a new device, up to its snapshot.
  FakeConnection online({String? deviceId, String language = 'en'}) {
    final connection = connect(deviceId ?? paired())
      ..say(ClientHello(app: '1.0.0', language: language));
    wait(100);
    return connection;
  }
}

/// A server without a network.
class FakeServerClient implements CompanionServerClient {
  /// Thrown by the next [bind]s.
  Exception? refusal;

  /// Thrown when the server closes.
  Exception? closeFailure;

  /// Who answers, while the server is open.
  CompanionRequests? requests;

  /// Where the server says it is.
  List<String> addresses = ['192.168.1.20'];

  int? port;

  /// What the server shows to devices, and its key.
  String? certificate;
  String? privateKey;

  /// The devices whose download was ended.
  final List<String> endedDownloads = [];

  /// Completes the next [bind], when a test holds it.
  Completer<void>? gate;

  @override
  Future<CompanionServer> bind({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
  }) async {
    this.port = port;
    this.certificate = certificate;
    this.privateKey = privateKey;
    await gate?.future;
    if (refusal case final refusal?) throw refusal;
    this.requests = requests;
    return _FakeServer(this);
  }
}

class _FakeServer implements CompanionServer {
  new(this._client);

  final FakeServerClient _client;

  @override
  int get port => kCompanionPort;

  @override
  List<String> get addresses => _client.addresses;

  @override
  void endDownload(String deviceId) => _client.endedDownloads.add(deviceId);

  @override
  Future<void> close() async {
    _client.requests = null;
    if (_client.closeFailure case final failure?) throw failure;
  }
}

/// The console's end of a link. It takes every message at once, until it is
/// [stall]ed.
class FakeConnection implements CompanionConnection {
  new(this.deviceId);

  @override
  final String deviceId;

  final StreamController<ClientMessage> _fromDevice = StreamController();
  final Completer<void> _sentAll = Completer();
  late final StreamSubscription<ServerMessage> _sending;
  bool _stalled = false;

  /// What the device got.
  final List<ServerMessage> got = [];

  bool isClosed = false;

  /// Thrown by [close].
  Exception? closeFailure;

  /// Whether the console does not read the device's commands now.
  bool get isUnread => _fromDevice.isPaused;

  void say(ClientMessage message) => _fromDevice.add(message);

  /// Breaks a message of the device.
  void garble() => _fromDevice.addError(const CompanionFormatException('JSON'));

  /// Writing to the socket fails.
  void breakDown() => _sentAll.completeError(Exception('broken pipe'));

  /// The socket is gone.
  void hangUp() => unawaited(_fromDevice.close());

  /// The socket takes one more message and then nothing.
  void stall() => _stalled = true;

  void release() {
    _stalled = false;
    _sending.resume();
  }

  /// Takes the messages so far out of [got].
  List<ServerMessage> take() {
    final messages = [...got];
    got.clear();
    return messages;
  }

  /// The answers in [got], by the id of their command.
  Map<int, CommandAnswer> get answers => {
    for (final Result(:id, :answer) in got.whereType<Result>()) id: answer,
  };

  @override
  Stream<ClientMessage> get messages => _fromDevice.stream;

  @override
  Future<void> sendAll(Stream<ServerMessage> messages) {
    _sending = messages.listen(
      null,
      onDone: _sentAll.complete,
      onError: _sentAll.completeError,
    );
    _sending.onData((message) {
      got.add(message);
      if (_stalled) _sending.pause();
    });
    return _sentAll.future;
  }

  @override
  Future<void> close() async {
    isClosed = true;
    unawaited(_sending.cancel());
    if (closeFailure case final failure?) throw failure;
  }
}

/// Settings that a test can break.
class FakeDeviceStore implements CompanionDeviceStore {
  CompanionSettings saved = const CompanionSettings();
  Exception? failure;

  /// Completes the next [save]s, when a test holds them.
  Completer<void>? gate;

  @override
  Future<CompanionSettings> load() async {
    _check();
    return saved;
  }

  @override
  Future<void> save(CompanionSettings settings) async {
    await gate?.future;
    _check();
    saved = settings;
  }

  void _check() {
    if (failure case final failure?) throw failure;
  }
}

/// A console whose state is what a test puts there.
class ScriptedConsole implements CompanionConsole {
  final StreamController<void> _changes = StreamController.broadcast();

  @override
  int revision = 1;

  Map<String, StateValue> state = {
    StateKeys.click: click(1),
    StateKeys.track(0): track('Drums'),
  };

  /// What [anchors] says next, once.
  Anchors? nextAnchors;

  /// What [levels] says, each time.
  LiveLevels level = const LiveLevels(tracks: [0], inputs: {});

  final Map<int, Wave> waves = {};

  /// Thrown by every reading.
  Exception? failure;

  /// Each command that ran.
  final List<Command> ran = [];

  /// What each command does. It is done at once unless a test says else.
  Future<CommandAnswer> Function(Command command) onRun = (_) async =>
      const .ok();

  int viewReads = 0;
  int levelReads = 0;

  bool get isWatched => _changes.hasListener;

  /// Says that something changed.
  void change([Map<String, StateValue> values = const {}]) {
    state.addAll(values);
    _changes.add(null);
  }

  void breakChanges() => _changes.addError(Exception('changes'));

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Map<String, StateValue> view({
    required Set<String> boards,
    required String language,
    required bool shelf,
  }) {
    viewReads++;
    _check();
    return {
      ...state,
      for (final board in boards)
        StateKeys.board(board): BoardInfo(
          sound: BoardSound(name: language, changed: false),
          runs: const [],
        ),
      if (shelf)
        StateKeys.shelf: const ShelfInfo(groups: [], families: [], saved: []),
    };
  }

  @override
  LiveLevels levels() {
    levelReads++;
    return level;
  }

  @override
  Anchors? anchors() {
    _check();
    final next = nextAnchors;
    nextAnchors = null;
    return next;
  }

  @override
  Wave? wave(int channel) => waves[channel];

  @override
  Future<CommandAnswer> run(Command command, {required String deviceId}) {
    ran.add(command);
    return onRun(command);
  }

  @override
  Future<ServedTake?> takeFiles(String takeId) async => takeId == 'take-1'
      ? const ServedTake(files: [], sampleRate: 48000)
      : null;

  @override
  Future<PeaksReply> takePeaks(String takeId) async =>
      const PeaksRefused(RouteReason.playing);

  @override
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  }) async => takeId == 'take-1' ? pedals(language) : null;

  @override
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  }) async => takeId == 'take-1'
      ? boardOf('$track $language ${ask.chains.keys.single}')
      : null;

  @override
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  }) async =>
      (takeId, track, name, deviceId) ==
          ('take-1', 'track:0', '5d41402a', 'tablet')
      ? const RemadeReply(.waiting)
      : null;

  @override
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  }) async => (takeId, track, name) == ('take-1', 'track:0', '5d41402a')
      ? RemadePiece(path: '/cache/a.wav', start: 44, bytes: piece)
      : null;

  @override
  Stream<bool> get takeArmed => Stream.value(true);

  void _check() {
    if (failure case final failure?) throw failure;
  }
}

/// The pedals of a take with a track whose sound is called [name].
TakePedalsReply pedals(String name) =>
    TakePedalsReply({'track:0': boardOf(name)});

/// A board without pedals whose sound is called [name].
TakeBoard boardOf(String name) => TakeBoard(
  board: BoardInfo(
    sound: BoardSound(name: name, changed: false),
    runs: const [],
  ),
  knobs: const KnobsInfo({}),
);

ClickInfo click(double gain) => ClickInfo(
  mode: ClickMode.rec,
  gain: gain,
  timing: RecordTiming.immediately,
);

TrackInfo track(String name) => TrackInfo(
  name: name,
  state: TrackState.playing,
  gain: 1,
  pan: 0,
  muted: false,
  parked: false,
  inputs: const [],
  locked: false,
  looks: const [],
);

Wave wave(int channel, List<int> peaks) =>
    Wave(channel: channel, peaks: Uint8List.fromList(peaks));
