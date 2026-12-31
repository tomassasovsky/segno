import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:local_storage_client/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/companion/application/companion_device_store.dart';
import 'package:settings_repository/settings_repository.dart';

/// A server without a network, for the console's side of phones and tablets.
class FakeCompanionServer implements CompanionServerClient, CompanionServer {
  /// The port that is open, or null.
  int? openPort;

  /// Whether another program has the port.
  bool isPortTaken = false;

  /// Holds the next [bind] until it completes, when a test sets it.
  Completer<void>? gate;

  /// How often [bind] was asked.
  int binds = 0;

  /// Who answers the devices, while a port is open.
  CompanionRequests? requests;

  @override
  List<String> addresses = ['192.168.1.20'];

  @override
  Future<CompanionServer> bind({
    required int port,
    required String certificate,
    required String privateKey,
    required CompanionRequests requests,
  }) async {
    binds++;
    await gate?.future;
    if (isPortTaken) throw const CompanionBindException('taken');
    openPort = port;
    this.requests = requests;
    return this;
  }

  @override
  int get port => openPort!;

  @override
  void endDownload(String deviceId) {}

  @override
  Future<void> close() async {
    openPort = null;
    requests = null;
  }

  /// Links [deviceId] and greets the console, as the app does.
  FakeCompanionConnection connect(String deviceId) {
    final connection = FakeCompanionConnection(deviceId);
    requests!.connected(connection);
    connection._fromDevice.add(const ClientHello(app: '1.0.0', language: 'en'));
    return connection;
  }
}

/// The console's end of a link that takes every message at once.
class FakeCompanionConnection implements CompanionConnection {
  /// Creates the link of [deviceId].
  new(this.deviceId);

  final _fromDevice = StreamController<ClientMessage>();
  StreamSubscription<ServerMessage>? _sending;

  /// Called with each message the device gets.
  void Function(ServerMessage message)? onMessage;

  @override
  final String deviceId;

  /// The device sends [message].
  void say(ClientMessage message) => _fromDevice.add(message);

  @override
  Stream<ClientMessage> get messages => _fromDevice.stream;

  @override
  Future<void> sendAll(Stream<ServerMessage> messages) {
    final sent = Completer<void>();
    _sending = messages.listen(
      (message) => onMessage?.call(message),
      onDone: sent.complete,
    );
    return sent.future;
  }

  @override
  Future<void> close() async {
    // Its future never completes in the fake time of a widget test.
    unawaited(_sending?.cancel());
  }
}

/// A console with nothing on it.
class EmptyCompanionConsole extends Fake implements CompanionConsole {
  @override
  int get revision => 0;

  @override
  Stream<void> get changes => const Stream.empty();

  @override
  Map<String, StateValue> view({
    required Set<String> boards,
    required String language,
    required bool shelf,
  }) => const {};

  @override
  Anchors? anchors() => null;

  @override
  Wave? wave(int channel) => null;
}

/// A paired device called [name].
CompanionDevice pairedDevice(String id, {required String name}) =>
    CompanionDevice(
      id: id,
      installId: 'install-$id',
      name: name,
      pairedAt: DateTime(2026, 12, 26),
      tokenHash: 'hash-$id',
    );

/// Settings with [devices] paired.
Future<SettingsRepository> companionSettings({
  bool enabled = true,
  List<CompanionDevice> devices = const [],
  FakeKeyValueStore? store,
}) async {
  final settings = SettingsRepository(store: store ?? FakeKeyValueStore());
  await SettingsCompanionDeviceStore(settings)
      .save(CompanionSettings(enabled: enabled, devices: devices));
  return settings;
}

/// The console's repository over [server] and [settings].
CompanionRepository companionRepository({
  required FakeCompanionServer server,
  required SettingsRepository settings,
}) => CompanionRepository(
  server: server,
  store: SettingsCompanionDeviceStore(settings),
  consoleName: 'Segno',
);
