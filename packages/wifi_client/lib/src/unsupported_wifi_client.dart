import 'package:wifi_client/src/wifi_client.dart';
import 'package:wifi_client/src/wifi_models.dart';

/// No-op client used on desktop / when the helper is absent.
class UnsupportedWifiClient implements WifiClient {
  /// Creates an [UnsupportedWifiClient].
  const new();

  @override
  bool get isSupported => false;

  @override
  Future<WifiStatus> status() async => WifiStatus.unsupported;

  @override
  Future<List<WifiNetwork>> scan() async => const [];

  @override
  Stream<void> changes() => const Stream.empty();

  @override
  Future<void> connect(String ssid, {String? psk}) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> forget(String ssid) async {}

  @override
  Future<void> setEnabled({required bool enabled}) async {}

  @override
  Future<void> setAutoConnect(String ssid, {required bool enabled}) async {}

  @override
  Future<void> changePassword(String ssid, String psk) async {}

  @override
  Future<bool> checkConnectivity() async => false;

  @override
  Future<bool> checkWiredConnectivity() async => false;

  @override
  Future<void> holdReconnects({required bool hold}) async {}
}
