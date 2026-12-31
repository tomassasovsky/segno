import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';

/// A console with one paired tablet, whose token is [token].
class FakeRequests implements CompanionRequests {
  static const token = 'secret-token';
  static const phoneToken = 'secret-token-of-the-phone';

  /// What it was asked to pair, and what it answers.
  final List<WireValue> pairAsks = [];
  final List<String> pairAddresses = [];
  PairStartReply startReply = const PairRefused(RouteReason.pairingClosed);
  PairFinishReply finishReply = const PairRefused(RouteReason.pairingClosed);

  /// Its takes, by their ids.
  final Map<String, ServedTake> takes = {};

  /// The pedals of every take of [takes], and the board that every ask gets.
  TakePedalsReply? pedals;
  TakeBoard? board;

  /// What it was asked about pedals, and what it throws for an ask.
  final List<Object?> pedalAsks = [];
  CompanionFormatException? pedalsRefusal;

  /// How far every remade sound is, and its pieces.
  RemadeReply? remadeReply;
  final Map<int, RemadePiece> pieces = {};

  /// What it was asked about remade sounds.
  final List<Object?> remadeAsks = [];
  void Function()? onPiece;
  PeaksReply peaksReply = const PeaksRefused(RouteReason.notFound);

  /// What every question throws, when it is set.
  Exception? failure;
  bool hasRoom = true;

  /// Whether the console still knows its devices.
  bool isPaired = true;
  void Function()? onFiles;
  void Function()? onMayConnect;
  void Function(CompanionConnection connection)? onConnected;

  final StreamController<bool> _paused = StreamController.broadcast();
  bool _isPaused = false;

  final StreamController<CompanionConnection> _connections = StreamController();
  late final StreamIterator<CompanionConnection> _links = StreamIterator(
    _connections.stream,
  );

  /// The next link that opens.
  Future<CompanionConnection> nextLink() async {
    await _links.moveNext();
    return _links.current;
  }

  void pauseDownloads({required bool paused}) {
    _isPaused = paused;
    _paused.add(paused);
  }

  @override
  HelloReply hello() {
    if (failure case final failure?) throw failure;
    return const HelloReply(consoleName: 'Segno', pairing: true);
  }

  @override
  PairStartReply startPairing(PairStartAsk ask, {required String address}) {
    pairAsks.add(ask);
    pairAddresses.add(address);
    return startReply;
  }

  @override
  Future<PairFinishReply> finishPairing(PairFinishAsk ask) async {
    pairAsks.add(ask);
    return finishReply;
  }

  @override
  Future<String?> deviceOf(String token) async {
    if (failure case final failure?) throw failure;
    if (!isPaired) return null;
    return switch (token) {
      FakeRequests.token => 'tablet',
      phoneToken => 'phone',
      _ => null,
    };
  }

  @override
  bool mayConnect(String deviceId) {
    onMayConnect?.call();
    return hasRoom;
  }

  @override
  void connected(CompanionConnection connection) {
    if (failure case final failure?) throw failure;
    onConnected?.call(connection);
    _connections.add(connection);
  }

  @override
  Future<ServedTake?> files(String takeId) async {
    onFiles?.call();
    return takes[takeId];
  }

  @override
  Future<PeaksReply> peaks(String takeId) async => peaksReply;

  @override
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  }) async {
    pedalAsks.add((takeId, language));
    return pedals;
  }

  @override
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  }) async {
    pedalAsks.add((takeId, track, ask, language));
    if (pedalsRefusal case final refusal?) throw refusal;
    return board;
  }

  @override
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  }) async {
    remadeAsks.add((takeId, track, name, deviceId));
    return remadeReply;
  }

  @override
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  }) async {
    remadeAsks.add((takeId, track, name, piece, deviceId));
    onPiece?.call();
    return pieces[piece];
  }

  @override
  Stream<bool> get downloadsPaused async* {
    yield _isPaused;
    yield* _paused.stream;
  }
}
