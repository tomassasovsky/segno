import 'package:wifi_client/wifi_client.dart';

/// App-facing WiFi API. Thin facade over [WifiClient] so presentation/cubits
/// never depend on the data package directly.
class WifiRepository {
  /// Creates a [WifiRepository] over [_client].
  const new({required this._client});

  final WifiClient _client;

  /// Whether the helper / radio stack is present.
  bool get isSupported => _client.isSupported;

  /// Current association + addressing, and the wired link's.
  Future<WifiStatus> status() => _client.status();

  /// Nearby networks from a scan.
  Future<List<WifiNetwork>> scan() => _client.scan();

  /// One event per change to the Wi-Fi state (see [WifiClient.changes]).
  Stream<void> changes() => _client.changes();

  /// Join [ssid]; [psk] null/empty for open networks.
  Future<void> connect(String ssid, {String? psk}) =>
      _client.connect(ssid, psk: psk);

  /// Drop the current association.
  Future<void> disconnect() => _client.disconnect();

  /// Remove a saved network by [ssid].
  Future<void> forget(String ssid) => _client.forget(ssid);

  /// Radio on/off.
  Future<void> setEnabled({required bool enabled}) =>
      _client.setEnabled(enabled: enabled);

  /// Whether the saved network [ssid] is joined on its own.
  Future<void> setAutoConnect(String ssid, {required bool enabled}) =>
      _client.setAutoConnect(ssid, enabled: enabled);

  /// Stores [psk] as the saved network [ssid]'s key without joining it.
  Future<void> changePassword(String ssid, String psk) =>
      _client.changePassword(ssid, psk);

  /// Whether the internet answers over Wi-Fi.
  Future<bool> checkConnectivity() => _client.checkConnectivity();

  /// Whether the internet answers over the wired link.
  Future<bool> checkWiredConnectivity() => _client.checkWiredConnectivity();

  /// Holds the appliance's background reconnect after a WiFi drop while
  /// [hold] is true (see [WifiClient.holdReconnects]).
  Future<void> holdReconnects({required bool hold}) =>
      _client.holdReconnects(hold: hold);
}
