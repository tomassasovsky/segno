import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';

/// A console with one paired tablet, whose token is [token].
class FakeRequests implements CompanionRequests {
  static const token = 'secret-token';
  static const phoneToken = 'secret-token-of-the-phone';

  /// What it was asked to pair, and what it answers.
  final List<PairAsk> pairAsks = [];
  final List<String> pairAddresses = [];
  PairReply pairReply = const PairRefused(RouteReason.pairingClosed);

  /// Its takes, by their ids.
  final Map<String, ServedTake> takes = {};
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
    return const HelloReply(
      consoleId: 'c0',
      consoleName: 'Segno',
      pairing: true,
    );
  }

  @override
  Future<PairReply> pair(PairAsk ask, {required String address}) async {
    pairAsks.add(ask);
    pairAddresses.add(address);
    return pairReply;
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
  Stream<bool> get downloadsPaused async* {
    yield _isPaused;
    yield* _paused.stream;
  }
}
