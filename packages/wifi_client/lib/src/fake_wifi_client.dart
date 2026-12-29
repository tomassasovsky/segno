import 'dart:async';

import 'package:wifi_client/src/wifi_client.dart';
import 'package:wifi_client/src/wifi_exception.dart';
import 'package:wifi_client/src/wifi_models.dart';

/// In-memory WiFi stack for driving the Network face off the appliance.
///
/// Selected by `--dart-define=SEGNO_FAKE_RADIOS=true`; off by default so a
/// shipped build can never present invented networks as real ones.
///
/// Opinionated rather than empty, because the point is to *reach* the states
/// the mockups draw: a saved network in range and associated, a saved one out
/// of range, a secured one to join, and an open one. Delays are deliberate —
/// a scan that resolves between frames never shows its spinner. Failure is
/// reachable on purpose: [workingPassphrase] is the only one that succeeds,
/// anything else fails as a wrong password, and a network out of range fails
/// as not found. Every change it makes is announced on [changes], as the
/// helper's monitor does.
class FakeWifiClient implements WifiClient {
  /// Creates a [FakeWifiClient].
  new();

  /// The one passphrase that joins a secured network.
  static const workingPassphrase = 'segno123';

  static const _statusDelay = Duration(milliseconds: 150);
  static const _scanDelay = Duration(milliseconds: 900);
  static const _actionDelay = Duration(milliseconds: 500);
  static const _joinDelay = Duration(milliseconds: 1600);

  final _changes = StreamController<void>.broadcast();

  bool _enabled = true;
  String _connected = 'MyHouseWTF_es';
  String _last = 'MyHouseWTF_es';

  /// Saved networks by SSID, with Connect automatically.
  final Map<String, bool> _autoConnect = {
    'MyHouseWTF_es': true,
    'MyHouseWTF_es_2.4G': true,
  };

  /// The Ethernet port, with a cable in. Public so a desktop run can reach
  /// the port without one (null).
  WiredStatus? wired = const WiredStatus(connected: true, ip: '192.168.50.213');

  /// What both connectivity checks answer. Public so a desktop run can reach
  /// "Connected · No internet".
  bool internet = true;

  /// Whether [status] fails as the helper does when it answers nothing
  /// readable. Public so a desktop run can reach a first read that failed.
  bool statusUnreadable = false;

  final List<WifiNetwork> _networks = [
    const WifiNetwork(
      ssid: 'MyHouseWTF_es',
      signal: -42,
      secured: true,
      saved: true,
    ),
    const WifiNetwork(
      ssid: 'MyHouseWTF_es_2.4G',
      signal: -80,
      secured: true,
      saved: true,
      inRange: false,
    ),
    const WifiNetwork(ssid: 'Studio 5G', signal: -48, secured: true),
    const WifiNetwork(ssid: 'Cafe Free', signal: -71, secured: false),
  ];

  @override
  bool get isSupported => true;

  @override
  Future<WifiStatus> status() async {
    await Future<void>.delayed(_statusDelay);
    if (statusUnreadable) {
      throw const WifiHelperException('segno-wifi-ctl: unreadable status');
    }
    final joined = _enabled && _connected.isNotEmpty;
    return WifiStatus(
      supported: true,
      enabled: _enabled,
      connected: joined,
      ssid: joined ? _connected : '',
      ip: joined ? '192.168.50.212' : '',
      signal: joined ? -42 : 0,
      autoConnect: Map.unmodifiable(_autoConnect),
      lastSsid: _autoConnect.containsKey(_last) ? _last : '',
      wired: wired,
    );
  }

  @override
  Future<List<WifiNetwork>> scan() async {
    await Future<void>.delayed(_scanDelay);
    if (!_enabled) return const [];
    return List.unmodifiable(_networks);
  }

  @override
  Stream<void> changes() => _changes.stream;

  @override
  Future<void> connect(String ssid, {String? psk}) async {
    await Future<void>.delayed(_joinDelay);
    final network = _networks.where((n) => n.ssid == ssid).firstOrNull;
    // A failed join leaves the network that was up where it was, the way the
    // helper brings it back (#1270 D13).
    final restored = _enabled && _connected.isNotEmpty ? _connected : null;
    if (network == null || !network.inRange) {
      throw WifiHelperException(
        'segno-wifi-ctl: join failed: not-found',
        restored: restored,
        join: WifiJoinError.notFound,
      );
    }
    if (network.secured && !network.saved && psk != workingPassphrase) {
      throw WifiHelperException(
        'segno-wifi-ctl: join failed: wrong-password',
        restored: restored,
        join: WifiJoinError.wrongPassword,
      );
    }
    _connected = ssid;
    _last = ssid;
    _autoConnect.putIfAbsent(ssid, () => true);
    _markSaved(ssid);
    _changes.add(null);
  }

  @override
  Future<void> disconnect() async {
    await Future<void>.delayed(_actionDelay);
    _connected = '';
    _changes.add(null);
  }

  @override
  Future<void> forget(String ssid) async {
    await Future<void>.delayed(_actionDelay);
    if (_connected == ssid) _connected = '';
    _autoConnect.remove(ssid);
    _networks.removeWhere((n) => n.ssid == ssid && !n.inRange);
    _changes.add(null);
    final index = _networks.indexWhere((n) => n.ssid == ssid);
    if (index < 0) return;
    final network = _networks[index];
    _networks[index] = WifiNetwork(
      ssid: network.ssid,
      signal: network.signal,
      secured: network.secured,
      inRange: network.inRange,
    );
  }

  @override
  Future<void> setEnabled({required bool enabled}) async {
    await Future<void>.delayed(_actionDelay);
    _enabled = enabled;
    if (!enabled) _connected = '';
    _changes.add(null);
  }

  @override
  Future<void> setAutoConnect(String ssid, {required bool enabled}) async {
    await Future<void>.delayed(_actionDelay);
    if (!_autoConnect.containsKey(ssid)) {
      throw WifiHelperException('segno-wifi-ctl: no saved network named $ssid');
    }
    _autoConnect[ssid] = enabled;
  }

  @override
  Future<void> changePassword(String ssid, String psk) async {
    await Future<void>.delayed(_actionDelay);
    if (!_autoConnect.containsKey(ssid)) {
      throw WifiHelperException('segno-wifi-ctl: no saved network named $ssid');
    }
  }

  @override
  Future<bool> checkConnectivity() async {
    await Future<void>.delayed(_actionDelay);
    return internet;
  }

  @override
  Future<bool> checkWiredConnectivity() => checkConnectivity();

  /// Whether reconnects are held, as the last [holdReconnects] left it.
  bool get reconnectsHeld => _reconnectsHeld;
  var _reconnectsHeld = false;

  @override
  Future<void> holdReconnects({required bool hold}) async {
    _reconnectsHeld = hold;
  }

  void _markSaved(String ssid) {
    final index = _networks.indexWhere((n) => n.ssid == ssid);
    if (index < 0) return;
    final network = _networks[index];
    _networks[index] = WifiNetwork(
      ssid: network.ssid,
      signal: network.signal,
      secured: network.secured,
      saved: true,
      inRange: network.inRange,
    );
  }
}
