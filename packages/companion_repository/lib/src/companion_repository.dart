import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_repository/src/companion_console.dart';
import 'package:companion_repository/src/companion_device_store.dart';
import 'package:companion_repository/src/companion_state.dart';
import 'package:companion_repository/src/device_link.dart';
import 'package:companion_repository/src/live_feed.dart';
import 'package:companion_repository/src/pairing_codes.dart';
import 'package:companion_server_client/companion_server_client.dart';
import 'package:crypto/crypto.dart';
import 'package:pairing_crypto/pairing_crypto.dart';

/// Pairs phones and tablets, and runs the session of each connected one.
///
/// Nothing that a device or the network does makes it throw: a server that
/// does not start is a state, and what breaks goes to the log.
class CompanionRepository {
  /// Creates a [CompanionRepository]. Devices see the console as
  /// [consoleName]. Its time is [now], in µs, which never goes back.
  new({
    required CompanionServerClient server,
    required this._store,
    required this.consoleName,
    Random? random,
    int Function()? now,
    void Function(String message)? log,
  }) : _client = server,
       _random = random ?? Random.secure(),
       _now = now ?? _timelineNow,
       _log = log ?? _logNothing;

  static int _timelineNow() => Timeline.now;

  static void _logNothing(String _) {}

  static const int _maxLinks = 4;

  final CompanionServerClient _client;
  final CompanionDeviceStore _store;

  /// What devices call the console. A device that is connected hears of a new
  /// name when it connects again.
  String consoleName;

  final Random _random;
  final int Function() _now;
  final void Function(String message) _log;

  late final PairingCodes _codes = PairingCodes(
    random: _random,
    now: _now,
    newId: () => _hex(16),
    onChanged: _publish,
  );
  late final String _consoleBoot = _hex(8);

  final StreamController<CompanionState> _states = StreamController.broadcast();
  CompanionState _state = const CompanionState();
  CompanionSettings _settings = const CompanionSettings();

  CompanionConsole? _console;
  late LiveFeed _feed;

  /// The last link of each device, by its id.
  final Map<String, DeviceLink> _links = {};

  Future<void>? _loading;
  bool _isRead = false;
  Future<void> _saving = Future.value();
  Future<void> _settling = Future.value();
  CompanionServer? _server;
  bool _startFailed = false;
  bool _closed = false;

  /// How things are now.
  CompanionState get state => _state;

  /// Each new [state].
  Stream<CompanionState> get states => _states.stream;

  /// Reads the paired devices and whether the server is on. Without them no
  /// server starts: a phone would pair with a console that has another id and
  /// other devices once they can be read. [setEnabled] tries again.
  Future<void> load() =>
      _loading ??= _load().whenComplete(() => _loading = null);

  Future<void> _load() async {
    if (_isRead) return;
    try {
      _settings = await _store.load();
    } on CompanionFormatException catch (error) {
      // Nothing in them can be kept.
      _log('companion: the saved settings are not readable: $error');
    } on Object catch (error) {
      _log('companion: the devices could not be read: $error');
      return;
    }
    _isRead = true;
    _publish();
    unawaited(_settle());
  }

  /// Turns the server on or off. Turning it on once more tries again after it
  /// failed.
  Future<void> setEnabled({required bool enabled}) async {
    await load();
    _startFailed = false;
    _change(enabled: enabled);
    if (!enabled) _codes.endExchanges();
    _publish();
    await Future.wait([_save(), _settle()]);
  }

  /// Shows a code, and a new one when it is used up, until [closePairing].
  void openPairing() {
    _codes.open();
    // The network may have given the console another address since.
    _publish();
  }

  /// Ends the code.
  void closePairing() => _codes.close();

  /// Forgets a device, and ends its link and its download.
  Future<void> forget(String deviceId) async {
    final kept = <CompanionDevice>[];
    for (final device in _settings.devices) {
      if (device.id == deviceId) {
        _codes.forget(device.installId);
      } else {
        kept.add(device);
      }
    }
    _change(devices: kept);
    _server?.endDownload(deviceId);
    _publish();
    await Future.wait([_save(), ?_links[deviceId]?.end(ByeReason.forgotten)]);
  }

  /// Gives the console to the devices. The server starts now when it is
  /// enabled.
  void attach(CompanionConsole console) {
    _console = console;
    _feed = LiveFeed(console: console, log: _log);
    unawaited(_settle());
  }

  /// Refuses new commands, says goodbye to every device and frees the port.
  Future<void> close() async {
    _closed = true;
    unawaited(_endLinks());
    _codes.close();
    await _settle();
    await _saving;
    await _states.close();
  }

  // The server.

  bool get _wanted =>
      _isRead &&
      _settings.enabled &&
      _console != null &&
      !_startFailed &&
      !_closed;

  /// Makes the server what the player wants, one time after another.
  Future<void> _settle() => _settling = _settling.then((_) async {
    if (_wanted == (_server != null)) return;
    if (_server case final server?) {
      await _stop(server);
    } else {
      await _start();
    }
  });

  Future<void> _start() async {
    try {
      var certificate = _settings.certificate;
      if (certificate == null) {
        certificate = ConsoleCertificate.generate();
        _change(certificate: certificate);
        await _save();
      }
      _server = await _client.bind(
        port: kCompanionPort,
        certificate: certificate.pem,
        privateKey: certificate.privateKeyPem,
        requests: _Requests(this),
      );
    } on Object catch (error) {
      _log('companion: the server did not start: $error');
      _startFailed = true;
    }
    _publish();
  }

  Future<void> _stop(CompanionServer server) async {
    await _endLinks();
    try {
      await server.close();
    } on Object catch (error) {
      _log('companion: the server did not close: $error');
    }
    _server = null;
    _publish();
  }

  // The links.

  /// Why no link may go on now, or null when it may.
  ByeReason? get _leaving {
    if (_closed) return ByeReason.shuttingDown;
    return _settings.enabled ? null : ByeReason.turnedOff;
  }

  Future<void> _endLinks() =>
      Future.wait([for (final link in _links.values) link.end(_leaving)]);

  bool _mayConnect(String deviceId) =>
      _leaving == null &&
      (_links.containsKey(deviceId) || _links.length < _maxLinks);

  void _connected(CompanionConnection connection) {
    final id = connection.deviceId;
    final link = DeviceLink(
      connection: connection,
      console: _console!,
      welcome: Welcome(consoleName: consoleName, boot: _consoleBoot),
      now: _now,
      onGreeted: (link) {
        _feed.add(link);
        _publish();
      },
      log: _log,
    );
    unawaited(_links[id]?.end(ByeReason.replaced));
    _links[id] = link;
    unawaited(_follow(link));
    // The device may be gone since its token was checked.
    final isKnown = _settings.devices.any((device) => device.id == id);
    if (_leaving ?? (isKnown ? null : ByeReason.forgotten) case final reason?) {
      unawaited(link.end(reason));
    }
  }

  Future<void> _follow(DeviceLink link) async {
    await link.run();
    _feed.remove(link);
    if (identical(_links[link.deviceId], link)) _links.remove(link.deviceId);
    _publish();
  }

  // The devices.

  PairStartReply _startPairing(PairStartAsk ask, {required String address}) {
    // Until the port is free, somebody may still knock.
    if (_leaving != null) return const PairRefused(.pairingClosed);
    return _codes.start(
      ask,
      address: address,
      certificateDer: _settings.certificate!.der,
    );
  }

  Future<PairFinishReply> _finishPairing(PairFinishAsk ask) async {
    if (_codes.code == null) return const PairRefused(.pairingClosed);
    final exchange = _codes.finish(ask);
    if (exchange == null) return const PairRefused(.wrongCode);
    final accepted = exchange.accepted ??= _accept(ask);
    await _save();
    return PairFinished(proof: exchange.proof, accepted: accepted);
  }

  /// Makes the device of [ask] a paired one, with a new token.
  PairAccepted _accept(PairFinishAsk ask) {
    final token = base64UrlEncode(_bytes(32));
    final others = [
      for (final device in _settings.devices)
        if (device.installId != ask.installId) device,
    ];
    final before = _settings.devices
        .where((device) => device.installId == ask.installId)
        .firstOrNull;
    final device = CompanionDevice(
      id: before?.id ?? _hex(16),
      installId: ask.installId,
      name: ask.deviceName,
      pairedAt: DateTime.now(),
      tokenHash: _hashOf(token),
    );
    _change(devices: [...others, device]);
    _publish();
    return PairAccepted(
      consoleName: consoleName,
      deviceId: device.id,
      token: token,
    );
  }

  String? _deviceOf(String token) {
    final hash = _hashOf(token);
    return _settings.devices
        .where((device) => device.tokenHash == hash)
        .firstOrNull
        ?.id;
  }

  static String _hashOf(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  List<int> _bytes(int count) => [
    for (var i = 0; i < count; i++) _random.nextInt(256),
  ];

  String _hex(int count) =>
      [for (final byte in _bytes(count)) byte.toRadixString(16).padLeft(2, '0')]
          .join();

  void _change({
    bool? enabled,
    ConsoleCertificate? certificate,
    List<CompanionDevice>? devices,
  }) => _settings = CompanionSettings(
    enabled: enabled ?? _settings.enabled,
    certificate: certificate ?? _settings.certificate,
    devices: devices ?? _settings.devices,
  );

  /// Saves the newest settings, one time after another. What cannot be saved
  /// holds until the console starts again. Nothing goes over settings that
  /// could not be read: the paired devices are in them.
  Future<void> _save() => _saving = _saving.then((_) async {
    if (!_isRead) return;
    try {
      await _store.save(_settings);
    } on Object catch (error) {
      _log('companion: the devices could not be saved: $error');
    }
  });

  void _publish() {
    final status = switch (_server) {
      _ when _closed || !_settings.enabled => CompanionStatus.off,
      _? => CompanionStatus.on,
      null when _startFailed || !_isRead => CompanionStatus.failed,
      null => CompanionStatus.starting,
    };
    final code = _codes.code;
    final addresses = status == CompanionStatus.on
        ? _server!.addresses
        : const <String>[];
    final next = CompanionState(
      status: status,
      addresses: addresses,
      code: code,
      codeEndsAt: _codes.endsAt,
      pairingLink: code == null || addresses.isEmpty
          ? null
          : PairingLink(
              consoleId: consoleIdOf(_settings.certificate!.der),
              code: code,
              addresses: [
                for (final host in addresses)
                  (host: host, port: kCompanionPort),
              ],
            ).text,
      devices: _settings.devices,
      connected: {
        for (final MapEntry(key: id, value: link) in _links.entries)
          if (link.isOnline) id,
      },
    );
    if (next == _state) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }
}

/// What the server asks a [CompanionRepository], apart from what the app may.
class _Requests implements CompanionRequests {
  const new(this._repository);

  final CompanionRepository _repository;

  CompanionConsole get _console => _repository._console!;

  @override
  HelloReply hello() => HelloReply(
    consoleName: _repository.consoleName,
    pairing: _repository._codes.code != null,
  );

  @override
  PairStartReply startPairing(PairStartAsk ask, {required String address}) =>
      _repository._startPairing(ask, address: address);

  @override
  Future<PairFinishReply> finishPairing(PairFinishAsk ask) =>
      _repository._finishPairing(ask);

  @override
  Future<String?> deviceOf(String token) async => _repository._deviceOf(token);

  @override
  bool mayConnect(String deviceId) => _repository._mayConnect(deviceId);

  @override
  void connected(CompanionConnection connection) =>
      _repository._connected(connection);

  @override
  Future<ServedTake?> files(String takeId) => _console.takeFiles(takeId);

  @override
  Future<PeaksReply> peaks(String takeId) => _console.takePeaks(takeId);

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
  Stream<bool> get downloadsPaused => _console.takeArmed;
}
